import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramApprovalFiler+Settlement.swift` | A decision and its Telegram receipt meet in either order. Only the returned message is edited and only a confirmed edit settles that copy |

extension TelegramApprovalFiler {
    enum Copy: Sendable {
        case approval(ApprovalRecord)
        case interaction(id: String, sessionID: String)

        var matterID: String {
            switch self {
            case .approval(let record): record.id
            case .interaction(let id, _): "interaction:" + id
            }
        }

        func receipt(for owed: Experience.Obligation, chat: String) throws -> Experience.Ref? {
            if case .approval(let record) = self, let fields = record.chatCard?.objectValue,
               fields[TelegramApprovalFiler.promptReceipt + chat] == .bool(true),
               let message = fields["messageId"]?.stringValue {
                let returned = Experience.Ref(source: owed.to, id: message)
                guard owed.phase == .letGo || owed.evidence == returned else { throw CocoaError(.fileReadCorruptFile) }
                return returned
            }
            guard owed.phase == .accepted, owed.evidence?.source == owed.to else { return nil }
            return owed.evidence
        }
    }

    func settleCopy(_ copy: Copy) async throws {
        if case .interaction(let id, _) = copy { try await recoverInteractionReceipt(id: id, dataRoot: dataRoot) }
        let store = ExperienceStore.at(dataRoot)
        guard let matter = try await store.experience(copy.matterID),
              let owed = matter.owes[Door.telegram(chat: "", thread: nil).key],
              case .telegram(let chat, _)? = Door(address: owed.to),
              let receipt = try copy.receipt(for: owed, chat: chat),
              !matter.claims.contains(where: { $0.claim == "telegram_settled" && $0.evidence.contains(receipt) }) else { return }
        guard let chatId = Int(chat), let messageId = Int(receipt.id), messageId > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let text: String
        var keyboard: [JSONValue] = []
        var finished = true
        switch copy {
        case .approval(let record):
            switch record.approvalDecision {
            case .approved: text = "Approved."
            case .denied: text = "Declined."
            case .canceled where record.replacedBy != nil: text = "Replaced by a new request."
            case .canceled where record.decidedByPersonsWord: text = "Decided in conversation."
            case .canceled: text = record.takenBackWords ?? "Canceled."
            case nil: return
            }
        case .interaction(let id, let sessionID):
            guard let card = try await interactions.interaction(id: id, sessionID: sessionID), !card.state.isOpen else { return }
            let descriptor = await InlineInteractionCoordinator.descriptor(for: card, dataRoot: dataRoot)
            let model = InlineCards.model(card, descriptor: descriptor)
            text = String([card.title, model.outcome ?? ""].map(NativeAppSecretRedactor.redactText)
                .filter { !$0.isEmpty }.joined(separator: "\n\n").prefix(3500))
            finished = !model.needsAttention
            if model.needsAttention, var retry = try await inbox.row(matter.id) {
                retry.actions = retry.actions?.filter { $0.call?.action == "card.try_again" }
                keyboard = try Self.buttons(retry, dataRoot: dataRoot)
            }
        }
        let key = (matter.id.hasPrefix("interaction:") ? "" : "approval:") + matter.id + ":" + chat
        do {
            try await settleChatCard(chatId: chatId, messageId: messageId, text: text, keyboard: keyboard)
        } catch let failure as TelegramAPIFailure where failure.messageIsGone {
            finished = true
        } catch {
            try noteEdit(key, issue: Self.errorDetail(error))
            throw error
        }
        try noteEdit(key, issue: nil)
        if finished {
            try await store.append([.claim(.init(claim: "telegram_settled", evidence: [receipt]))], to: matter.id, durable: true)
        }
    }

    private static func errorDetail(_ error: Error) -> String {
        TurnSecretRedactor.redactText(NativeAppSecretRedactor.redactText(error.localizedDescription))
    }

    func deliveryFault(_ error: Error) async {
        let detail = Self.errorDetail(error)
        nativeLog("[telegram-card] %@", detail)
        do {
            try await TelegramErrorLog.append(.object([
                "id": .string(UUID().uuidString), "at": .string(NativeTimestampFormat.fractionalZulu(Date())),
                "context": .string("card_settlement"), "error": .string(detail)
            ]), to: dataRoot.appendingPathComponent("telegram/errors.jsonl"))
        } catch { nativeLog("[telegram-card] delivery error log unavailable: %@", error.localizedDescription) }
    }
}
