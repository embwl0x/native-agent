import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ApprovalChatCards.swift` | One mirror writes the ask's card in the user's conversation when owed, then accepts the door with the row |

public enum ApprovalChatCards {
    public static func canResolve(_ approval: ApprovalRecord) -> Bool {
        !approval.payloadPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static let unavailableText = """
        The details of this request are missing. Refresh approvals to check again. \
        You can decide once the details are available.
        """

    public enum Outcome: Sendable, Equatable {
        case posted(String)
        case skipped
        case failed
    }

    @discardableResult
    public static func post(
        _ record: ApprovalRecord,
        dataRoot: URL
    ) async -> Outcome {
        guard record.status == "pending", !record.isAgentsOwnDecision else { return .skipped }
        return await mirror(record.id, rowID: "approval-card-" + record.id, dataRoot: dataRoot) { sessionID in
            try cardRow(record, sessionID: sessionID, dataRoot: dataRoot)
        }
    }

    static func mirror(_ matterID: String, rowID: String, dataRoot: URL,
                       row: (_ sessionID: String) throws -> JSONValue) async -> Outcome {
        do {
            let forPerson = ForPerson.at(dataRoot)
            guard let matter = try await forPerson.matter(matterID),
                  let owed = matter.owes[Door.conversation("").key], !owed.phase.isSettled,
                  let door = Door(address: owed.to), case .conversation(let sessionID) = door else { return .skipped }
            guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID else {
                throw ApprovalInboxError.malformedResponse("invalid conversation door \(sessionID)")
            }
            let card = try row(sessionID)
            try await settle {
                try await appendRow(card, sessionID: sessionID, dataRoot: dataRoot, uniqueRunID: rowID)
                try await forPerson.accepted(matter.id, door, evidence: .init(source: Matter.messages(sessionID), id: rowID))
            }
            return .posted(sessionID)
        } catch {
            nativeLog("[approval-chat-card] mirror into the user's conversation failed: %@", error.localizedDescription)
            return .failed
        }
    }

    public static func promptPending(dataRoot: URL, telegram: TelegramApprovalFiler) async {
        await promptPendingInteractions(dataRoot: dataRoot, telegram: telegram)
    }

    static func ownerDM(dataRoot: URL) throws -> Int? {
        guard let config = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false), config.tokenConfigured,
              let owner = config.ownerUserId.flatMap({ Int(exactly: $0) })
        else { return nil }
        return owner
    }

    public static func deliverAttentionPrompt(id: String, chatId: Int, interactions: InlineInteractionCoordinator) async -> NotificationDeliveryOutcome {
        let dataRoot = interactions.dataRoot
        if id.hasPrefix("interaction:") {
            return await deliverInteractionAttentionPrompt(id: String(id.dropFirst("interaction:".count)), chatId: chatId, interactions: interactions)
        }
        let inbox = ApprovalInbox(root: dataRoot)
        let receipt = "telegram_prompt_delivered:\(chatId)"
        do {
            let record = try await inbox.get(id)
            if record.chatCard?.objectValue?[receipt] == .bool(true) { return .delivered }
            guard record.status == "pending" else { return .notDelivered(reason: "The approval is no longer pending") }
            guard let telegram = runningTelegram(for: dataRoot) else { return .notDelivered(reason: "The Telegram approval sender is not running") }
            try await telegram.promptChatCard(record, chatId: chatId)
            let saved = try await inbox.get(id)
            if saved.chatCard?.objectValue?[receipt] == .bool(true) { return .delivered }
            return .unknown(sent: true, reason: "The approval prompt has no saved delivery receipt; reconcile its prompt transaction")
        } catch {
            if let failure = error as? NotificationDeliveryFailure { return failure.outcome }
            if TelegramAPIFailure.isKnownNotDelivered(error) { return .notDelivered(reason: error.localizedDescription) }
            return .unknown(sent: true, reason: error.localizedDescription)
        }
    }

    private static func cardRow(_ record: ApprovalRecord, sessionID: String, dataRoot: URL) throws -> JSONValue {
        let face = record.matter(dataRoot: dataRoot)
        let content = [face.title, face.summary, face.words]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let summary = try JSONValue.object([
            "status": .string("waiting_approval"), "approvalId": .string(record.id),
            "tool": .string(record.action), "reason": .string(face.summary),
        ]).serialize(pretty: false)
        return .object([
            "id": .string("approval-card-\(record.id)"),
            "sessionId": .string(sessionID),
            "role": .string("tool"),
            "content": .string(content),
            "createdAt": .string(ISO8601DateFormatter().string(from: Date())),
            "source": .string("approval"),
            "runId": .string("approval-card-\(record.id)"),
            "metadata": .object([
                "kind": .string(ChatTranscriptToolMessageKind.approvalPending),
                "toolName": .string(record.action),
                "approvalId": .string(record.id),
                "resultSummary": .string(summary),
            ]),
        ])
    }

    static func appendRow(_ row: JSONValue, sessionID: String, dataRoot: URL, uniqueRunID: String? = nil) async throws {
        let path = dataRoot.appendingPathComponent("chat/messages", isDirectory: true)
            .appendingPathComponent("\(sessionID).jsonl")
        try await ContactThread.append(row, to: path, uniqueRunID: uniqueRunID)
        await publishTranscriptChanges(sessionID: sessionID, dataRoot: dataRoot)
    }

    static func publishTranscriptChanges(sessionID: String, mirrorID: String? = nil, dataRoot: URL) async {
        do {
            try await ChatSessionIndexFile.recordTranscriptRewrite(sessionID: sessionID, mirrorID: mirrorID, dataRoot: dataRoot) { path in
                if let read = DurableFiles.cachedJSONL(path, at: ContactThread.regularFileRevision(at: path)) { return read.rows.count }
                return try ChatTranscriptLineCountCache.shared.count(at: path, recount: TurnRunner.countJSONLLines(at:))
            }
        } catch {
            nativeLog("[approval-chat-card] transcript generation bump failed: %@", error.localizedDescription)
        }
        for id in Set([sessionID, mirrorID].compactMap { $0 }) {
            NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: id), subject: id as NSString)
        }
    }
}
