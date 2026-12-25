import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `MobileNotificationActions.swift` | Checked decisions and authenticated replies, kept and sent without opening Chat |

enum MobileNotificationActions {
    struct Response: Sendable {
        let action: String
        let category: String
        let approvalID: String?
        let sessionID: String?
        let replyEnvelope: BridgeMessage?
        let text: String?
        let destination: PhoneDestination
        let source: String?
        init(_ response: UNNotificationResponse) {
            action = response.actionIdentifier
            let content = response.notification.request.content
            category = content.categoryIdentifier
            approvalID = content.userInfo["approvalId"] as? String
            sessionID = content.userInfo["sessionId"] as? String
            replyEnvelope = (content.userInfo[MobileNotificationRouting.replyEnvelopeKey] as? String)
                .flatMap { try? MobileNotificationRouting.decodeReplyEnvelope($0) }
            text = (response as? UNTextInputNotificationResponse)?.userText
            destination = PhoneDestination(notification: content.userInfo, envelope: replyEnvelope)
            source = content.userInfo["source"] as? String
        }
        var isAction: Bool {
            [MobileNotificationRouting.approve, MobileNotificationRouting.deny, MobileNotificationRouting.reply].contains(action)
        }
    }

    @MainActor
    static func handle(_ response: Response) async {
        do {
            switch (response.category, response.action) {
            case (MobileNotificationRouting.approvalCategory, MobileNotificationRouting.approve),
                 (MobileNotificationRouting.approvalCategory, MobileNotificationRouting.deny):
                PhoneDestinations.shared.open(response.destination)
                guard let alert = verifiedAlert(response), let id = alert.metadata["userInfo.approvalId"], id == response.approvalID else {
                    throw MobileIntentRuntime.failure(
                        "This alert couldn't be checked against your Mac, so nothing was sent. Read the request in your Inbox and decide there.")
                }
                guard let shown = alert.metadata["userInfo.\(BridgeMessage.shownRequestKey)"] else {
                    throw MobileIntentRuntime.failure(
                        "This alert doesn't say exactly what it showed, so nothing was sent. Read the request in your Inbox and decide there.")
                }
                let approve = response.action == MobileNotificationRouting.approve
                let words = try await MobileIntentRuntime.decide(id: id, approve: approve, shown: shown, pairing: alert.pairing)
                SystemToastCenter.shared.push(success: words ?? (approve ? "Approved on your Mac." : "Declined on your Mac."))
            case (MobileNotificationRouting.messageCategory, MobileNotificationRouting.reply):
                guard let text = response.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MobileIntentRuntime.failure("The notification reply is empty.")
                }
                try await keepReply(text, response)
            default:
                throw MobileIntentRuntime.failure("This notification action is unavailable.")
            }
        } catch {
            SystemToastCenter.shared.push(error: error.localizedDescription, autoDismissAfter: nil)
        }
    }

    @MainActor
    private static func keepReply(_ text: String, _ response: Response) async throws {
        let store = ChatStore.shared
        let session = response.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = verifiedAlert(response).flatMap { session != nil && MobileNotificationRouting.replySession($0.metadata) == session ? $0 : nil }
        let message = alert?.metadata["userInfo.messageId"]?.trimmedNonEmpty
        let held = message.map { id in
            let key = MobileTranscriptRow.key(id)
            let answer = session.flatMap { ConversationShelf.shared.room($0).messages.first { $0.id.uuidString == key && !$0.isStreaming } }
            let opening = answer?.text.trimmedNonEmpty
            return InHand(.message, line: opening.map(InHand.line) ?? "The answer I sent you", message: id, session: session)
        }
        let reply = OutgoingSend(id: UUID(), sessionID: session, text: text, inHand: held, controls: .defaults, attachments: [], createdAt: Date(),
                                 pairingFingerprint: alert?.pairing ?? "",
                                 stopped: alert == nil ? OutgoingStop(cause: .user, detail: "I couldn't check which Mac this was for.") : nil)
        do { try await store.keepReply(reply) }
        catch {
            let kept = store.isOnlyKept(reply.id) || store.wasSubmitted(reply.id)
            try await notice(for: reply, kept: kept)
            throw error
        }
        if let row = store.outgoingSend(reply.id), row.stopped != nil || row.reached == .waiting || row.reached == .leaving {
            try await notice(for: reply, kept: true)
        }
    }

    @MainActor
    private static func notice(for reply: OutgoingSend, kept: Bool) async throws {
        let content = MobileNotificationRouting.plain(kept ? "reply_waiting" : "reply_unsaved", name: iCloudSyncEngine.shared.agentDisplayName)
        content.userInfo["screen"] = "chat"
        if reply.pairingFingerprint == ChatStore.shared.currentPairing { content.userInfo["sessionId"] = reply.sessionID }
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: reply.id.uuidString, content: content, trigger: nil))
    }

    @MainActor
    private static func verifiedAlert(_ response: Response) -> (metadata: [String: String], pairing: String)? {
        guard let secret = iCloudBridge.shared.pairingSecretForPhoneRequests, let pairing = AgentNameCache.fingerprint(secret),
              let envelope = response.replyEnvelope,
              envelope.sender == "mac", envelope.verifySignature(secret: secret),
              let metadata = envelope.metadata, metadata[BridgeMessage.notificationPairingKey] == pairing else { return nil }
        return (metadata, pairing)
    }
}
