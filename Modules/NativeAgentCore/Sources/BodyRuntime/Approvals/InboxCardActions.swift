import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
import DeskCore
// Blueprint: | `InboxCardActions.swift` | Inbox actions change the matter's reading; putting away an open ask first declines through its resolver, and one whose approval is gone is only put away |

public protocol InboxCardActionEffects: Sendable {
    func interactionAction(id: String, action: String, dataRoot: URL, quiet: Bool, turn: Turn) async throws
    func resolveApproval(id: String, decision: String, dataRootOverride: URL?, turn: Turn) async throws
    func chatClient(dataRoot: URL) -> TurnRunner
    @MainActor func openApprovals() async throws
    @MainActor func openChatDraft(_ draft: String) async throws
    @MainActor func openSpokenChat(_ sessionID: String) async throws
}

public enum InboxCardActions {
    public static func perform(
        _ id: String, action: String, quiet: Bool = false,
        dataRootOverride: URL?, turn: Turn, effects: any InboxCardActionEffects
    ) async throws {
        let root = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let endpointAction = InboxActionVocabulary.normalizedAction(action)
        if id.hasPrefix("interaction:"), endpointAction != "read" {
            let putsAway = ["archive", "dismiss"].contains(endpointAction)
            do {
                try await effects.interactionAction(id: id, action: putsAway ? "reject" : endpointAction, dataRoot: root, quiet: quiet, turn: turn)
            } catch InlineInteractionCoordinator.ResolveError.alreadySettled where putsAway {
            }
            if !putsAway { return }
        }
        if endpointAction == "reply" {
            throw NSError(
                domain: "NativeAgentSwiftOnly",
                code: -410,
                userInfo: [NSLocalizedDescriptionKey: "Reply requires text input; use inboxReply(id:text:) instead of inboxAction(id:\"reply\")."]
            )
        }
        guard InboxActionVocabulary.nativeActionIDs.contains(endpointAction) else {
            throw NSError(domain: "NativeAgentSwiftOnly", code: -410, userInfo: [
                NSLocalizedDescriptionKey: "Unknown inbox action: \(endpointAction)"
            ])
        }

        if endpointAction == "archive" || endpointAction == "dismiss",
           let matter = try await ForPerson.at(root).matter(id), matter.owes["decide"]?.phase.isSettled == false,
           let approval = matter.evidence.first(where: { $0.source == Matter.approvals }) {
            do {
                try await effects.resolveApproval(id: approval.id, decision: InboxActionVocabulary.ApprovalAction.reject.rawValue,
                    dataRootOverride: root, turn: turn)
            }
            catch ApprovalInboxError.alreadyResolved { }
            catch ApprovalInboxError.notFound { }
        }
        if endpointAction == "read" || endpointAction == "archive" || endpointAction == "dismiss" {
            try await setReading(id: id, action: endpointAction, dataRoot: root)
            return
        }
        if InboxActionVocabulary.isApprovalDecision(endpointAction) {
            do {
                try await effects.resolveApproval(id: id, decision: endpointAction, dataRootOverride: dataRootOverride, turn: turn)
            } catch ApprovalInboxError.alreadyResolved(let resolvedID, let status) {
                nativeLog("[inbox] inboxAction(\(endpointAction)) id=\(resolvedID): already resolved (\(status)); treating as success")
            } catch {
                nativeLog("[inbox] inboxAction(\(endpointAction)) id=\(id): \(error)")
                throw error
            }
            return
        }
        if endpointAction == "open_approvals" {
            if !quiet { try await effects.openApprovals() }
            try await setReading(id: id, action: "read", dataRoot: root)
            return
        }
        if endpointAction == "act" {
            guard let item = try await ForPerson.at(root).inbox().first(where: { $0.id == id }) else {
                throw NSError(
                    domain: "NativeAgentSwiftOnly",
                    code: -410,
                    userInfo: [NSLocalizedDescriptionKey: "Inbox item \(id) not found"]
                )
            }
            switch resolvePrimaryAction(for: item) {
            case .openApprovals:
                if !quiet { try await effects.openApprovals() }
            case .chatDraft(let draft):
                if !quiet { try await effects.openChatDraft(draft) }
            case .chatSpoken(let message):
                let spokenSession = try await postSpokenInboxMessage(message: message, item: item, dataRoot: root, turn: turn, effects: effects)
                if !quiet { try await effects.openSpokenChat(spokenSession) }
            case .diskCleanup:
                let message = try await NativeAgentEngine.cleanUpDiskHygiene(dataRoot: root, matterID: item.id)
                nativeLog("[inbox] inboxAction(act) disk_hygiene: \(message)")
                return
            case .unresolved(let reason):
                throw NSError(
                    domain: "NativeAgentSwiftOnly",
                    code: -410,
                    userInfo: [NSLocalizedDescriptionKey:
                        "Inbox item \(id): no primary action for this shape (\(reason)). "
                        + "Use the explicit archive/dismiss/approve/reject actions, "
                        + "or open the item for full context."]
                )
            }
            try await setReading(id: id, action: "read", dataRoot: root)
            return
        }
        throw NSError(
            domain: "NativeAgentSwiftOnly",
            code: -410,
            userInfo: [NSLocalizedDescriptionKey: "Inbox action \(endpointAction) has no native resolver"]
        )
    }

    public enum InboxPrimaryActionResolution: Equatable, Sendable {
        case openApprovals
        case chatDraft(draft: String)
        case chatSpoken(message: String)
        case diskCleanup
        case unresolved(reason: String)
    }

    public static func resolvePrimaryAction(for item: InboxItemRecord) -> InboxPrimaryActionResolution {
        if item.isApprovalBacklogCard {
            return .openApprovals
        }
        if item.source == "disk_hygiene" {
            return .diskCleanup
        }
        if item.isProactiveCard {
            return .unresolved(reason: "unmapped proactive card — no approval link")
        }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty && summary.isEmpty {
            return .unresolved(reason: "no linked approval/execution and no referenceable content")
        }
        if isAgentVoiceCard(item) {
            return .chatSpoken(
                message: inboxSpokenMessageText(title: title, summary: summary, detail: item.detail)
            )
        }
        return .chatDraft(draft: inboxChatDraftText(title: title, summary: summary))
    }

    static let agentVoiceCardSources: Set<String> = ["idle_checkin"]

    static func isAgentVoiceCard(_ item: InboxItemRecord) -> Bool {
        agentVoiceCardSources.contains(item.source.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func inboxSpokenMessageText(title: String, summary: String, detail: String?) -> String {
        var parts: [String] = []
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { parts.append("**\(title)**") }
        if !summary.isEmpty, summary != title { parts.append(summary) }
        if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            parts.append(detail)
        }
        return parts.joined(separator: "\n\n")
    }

    static func inboxChatDraftText(title: String, summary: String) -> String {
        var draft = "Re: \(title.isEmpty ? summary : title)"
        if !title.isEmpty && !summary.isEmpty {
            let capped = summary.count > 280 ? String(summary.prefix(280)) + "…" : summary
            draft += " — \(capped)"
        }
        return draft + "\n\n"
    }

    private static func postSpokenInboxMessage(message: String, item: InboxItemRecord, dataRoot: URL,
        turn: Turn, effects: any InboxCardActionEffects) async throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "NativeAgentSwiftOnly", code: -423, userInfo: [NSLocalizedDescriptionKey: "This inbox message has no content to deliver."])
        }
        let sessionId: String
        if let own = item.chat_session_id {
            guard NativeAgentChatSessionID.normalizedPathComponent(own) == own else {
                throw NSError(domain: "NativeAgentSwiftOnly", code: -423, userInfo: [NSLocalizedDescriptionKey:
                    "This inbox card's conversation is invalid. Repair its conversation link before delivering it."])
            }
            sessionId = own
        } else {
            guard let anchor = try ConversationAnchor.checkedCurrent(dataRoot: dataRoot) else {
                throw NSError(domain: "NativeAgentSwiftOnly", code: -423, userInfo: [NSLocalizedDescriptionKey:
                    "This inbox card has no conversation and no current conversation is anchored. Open your conversation, then retry this card."])
            }
            sessionId = anchor.sessionId
        }
        let client = effects.chatClient(dataRoot: dataRoot)
        let outcome = try await client.speakProactively(
            content: trimmed,
            caller: .inboxCard,
            idempotencyKey: TurnRunner.proactiveSpeechIdempotencyKey(
                scope: "inbox:\(item.id)",
                content: trimmed
            ),
            sessionId: sessionId,
            turn: turn
        )
        switch outcome {
        case .posted(let destination, _, _), .duplicate(let destination, _, _):
            return destination
        }
    }

    private static func setReading(id: String, action: String, dataRoot: URL) async throws {
        let forPerson = ForPerson.at(dataRoot)
        guard try await forPerson.matter(id) != nil else {
            throw NSError(domain: "NativeAgentSwiftOnly", code: -410,
                userInfo: [NSLocalizedDescriptionKey: "Inbox item \(id) not found. Refresh the inbox before acting."])
        }
        switch action {
        case "read": try await forPerson.know(id, by: .seen)
        case "archive": try await forPerson.putAway(id, .archived)
        case "dismiss": try await forPerson.putAway(id, .dismissed)
        default:
            throw NSError(domain: "NativeAgentSwiftOnly", code: -410,
                userInfo: [NSLocalizedDescriptionKey: "Unknown inbox reading: \(action)"])
        }
    }
}
