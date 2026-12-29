import NativeAgentShared
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `HumanConversationReplyService.swift` | `HumanConversationReplies.reply` |

public actor HumanConversationReplies {
    let dataRoot: URL
    let sender: any AgentBridgeCompletionSending
    let lifecycle: ReplyCompletionLedger
    let append: @Sendable (String, String, String, String, Turn) async throws -> Void

    init(dataRoot: URL, sender: any AgentBridgeCompletionSending,
         append: @escaping @Sendable (String, String, String, String, Turn) async throws -> Void) {
        self.dataRoot = dataRoot
        self.sender = sender
        lifecycle = ReplyCompletionLedger.humanReplies(dataRoot: dataRoot, ownerInstanceId: ReplyCompletionLedger.processOwnerInstanceId)
        self.append = append
    }

    public func reply(turn: Turn, input: [String: JSONValue]) async throws -> JSONValue {
        guard let id = input["conversation_session_id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }),
              let raw = input["last_message_id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }),
              let text = input["text"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 16000 else {
            return failure("missing_reply", "Open the conversation, then supply the reply text.")
        }
        guard turn.verifiedSessionID != id else {
            return failure("current_turn", "This is the active conversation. Reply normally here; no separate send is needed.")
        }
        let snapshot = try await HumanConversationReader.read(sessionID: id, dataRoot: dataRoot)
        guard let place = HistoryPlace(reference: raw, session: id) else {
            return failure("conversation_changed", "Name the last message in the opened conversation.")
        }
        let expected: String
        if snapshot.lastMessageID == place.message { expected = place.message }
        else {
            let link = try await ChatHistoryIndex.shared(dataRoot: dataRoot).messageTurn(place.reference, exact: true)
            guard link.issue == nil else { return failure("conversation_changed", "Reopen the conversation for its last message.") }
            expected = link.message
        }
        guard snapshot.complete, snapshot.lastMessageID == expected,
              HumanConversationReader.routeAvailable(snapshot.route), let envelope = snapshot.route else {
            return failure("conversation_changed", "The conversation changed or its reply destination is unavailable. Reopen it before replying.")
        }
        let saved = envelope.replyRoute
        let route = AgentBridgeCompletionRoute(surface: saved.surface, sessionId: id,
            destinationId: saved.destinationId, threadId: saved.threadId, sourceKey: saved.sourceKey,
            replyTo: saved.replyTo, correlationId: saved.correlationId, requesterUserId: saved.requesterUserId)
        let deliveryID = "human-reply:" + SHA256Hex.of(utf8: id + "\u{1f}" + expected)
        let requestDigest = SHA256Hex.of(utf8: id + "\u{1f}" + expected + "\u{1f}" + text)
        do {
            let artifacts = try AgentBridgeCompletionRouter.artifacts(deliveryId: deliveryID,
                text: text, attachments: [])
            try await sender.preflight(surface: saved.surface, route: route, artifacts: artifacts)
        } catch {
            return failure("unavailable", "This conversation's delivery connection is unavailable. Nothing was saved or sent.")
        }
        let claim = try await lifecycle.claim(deliveryId: deliveryID, requestDigest: requestDigest, sessionId: id,
                                             responseRunId: deliveryID, route: route, sentFrom: turn.verifiedSessionID)
        switch claim {
        case .start: break
        case .cached, .settled:
            return failure("already_attempted", "This reply already has a recorded attempt. Read the conversation; do not resend it.")
        case .inProgress, .outcomeUnknown:
            return failure("outcome_unknown", "A prior reply may have been delivered. Do not resend it.")
        case .conflict:
            return failure("reply_changed", "A reply is already bound to this conversation view. Reopen it before composing another.")
        }
        guard let release = lifecycle.carry(deliveryID) else { return failure("already_attempted", "A reply is already underway.") }
        defer { release() }
        var committed = false
        let readWith = MessageFacts.locator("chat.message", ["session_id": .string(id), "message_id": .string(deliveryID)])
        func facts(_ reached: JSONValue? = nil) -> JSONValue {
            var facts = JSONValue.objectOrEmpty(MessageFacts.project(id: deliveryID,
                accepted: committed ? MessageFacts.evidence("conversation_transcript", deliveryID) : nil,
                reached: reached, readWith: readWith))
            switch reached?.objectValue?["state"]?.stringValue {
            case "observed":
                facts["standing"] = .string("Arrived at the destination")
                facts["delivered_at"] = .string(NativeTimestampFormat.fractionalZulu(Date()))
            case "failed": facts["standing"] = .string("Delivery failed before dispatch")
            default: facts["standing"] = .string("I haven’t seen a matching destination receipt")
            }
            return .object(facts)
        }
        do {
            try await append(id, expected, text, deliveryID, turn)
            committed = true
            let response = ChatResponse(runId: deliveryID, model: "explicit-assistant-reply",
                                                         output: text, sessionId: id)
            try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: requestDigest)
            let delivery = await AgentBridgeCompletionRouter.deliver(turn: turn, deliveryId: deliveryID,
                requestDigest: requestDigest, text: text, attachments: [], route: route,
                sender: sender, lifecycle: lifecycle, notifyRequestedResult: false)
            let reached: JSONValue?
            let evidenceError: String?
            do {
                reached = try await recipientEvidence(delivery, id: deliveryID, route: route)
                evidenceError = nil
            } catch {
                reached = nil
                evidenceError = error.localizedDescription
            }
            let message = switch reached?.objectValue?["state"]?.stringValue {
            case "observed": "Reply saved and received at the recorded destination."
            case "failed": "Reply saved in the conversation. The delivery route reported a failure."
            default: "Reply saved in the conversation. Recipient delivery is unconfirmed. Do not resend automatically."
            }
            return try ReplySent(sessionID: id, messageID: deliveryID, title: snapshot.title, delivery: delivery.delivery, message: message,
                                 detail: delivery.reason ?? evidenceError, messageFacts: facts(reached)).answer(status: delivery.status)
        } catch {
            try? await lifecycle.markOutcomeUnknown(deliveryId: deliveryID, requestDigest: requestDigest,
                                                    detail: "explicit_reply_interrupted")
            return .object(["status": .string("outcome_unknown"), "session_id": .string(id), "message_id": .string(deliveryID),
                "message_facts": facts(), "detail": .string(error.localizedDescription), "ok": .bool(false),
                "message": .string("I haven’t seen a destination receipt for this reply. Nothing was resent.")])
        }
    }

    private func recipientEvidence(_ delivery: AgentBridgeCompletionDelivery, id: String,
                                   route: AgentBridgeCompletionRoute) async throws -> JSONValue? {
        if ["failed_pre_dispatch", "rejected", "failed_before_answer"].contains(delivery.status) {
            return MessageFacts.evidence(delivery.delivery, id, state: "failed")
        }
        switch route.kind {
        case .telegram:
            guard delivery.status == "completed",
                  let loop = await BackgroundLoopLifetimes.shared.loopRunner(loopId: "telegram_poll") as? TelegramPollLoop,
                  loop.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL,
                  let raw = route.destinationId, let chat = Int(raw),
                  let message = try loop.replyMessageID(run: id, session: route.sessionId,
                      destination: TelegramDestination(chatId: chat, threadId: route.threadId.flatMap(Int.init))) else { return nil }
            return MessageFacts.evidence("telegram_chat_message", "\(chat):\(message)")
        case .slack:
            let row = try await SlackInboundDeliveryJournal(dataRoot: dataRoot).answerRecord(runId: id, originRunId: id)
            guard let row, row.assistantSessionId == route.sessionId, row.inbound.channelId == route.destinationId,
                  row.inbound.replyThreadTs == route.threadId,
                  (row.assistantRunId == id && row.phase == .delivered) || row.settledAssistantRuns?[id] == "delivered" else { return nil }
            return MessageFacts.evidence("slack_channel_post", row.inbound.eventId)
        case .callerResult:
            guard delivery.status == "completed", delivery.delivery == "retained_caller_result", delivery.artifactCount > 0 else { return nil }
            return MessageFacts.evidence("retained_caller_result", id)
        default: return nil
        }
    }
    private func failure(_ status: String, _ message: String) -> JSONValue {
        .object(["status": .string(status), "message": .string(message), "ok": .bool(false)])
    }
}
