import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactReturns.swift` | Returned contact happening publication and retained evidence locators. |

actor ContactReturns {
    static let shared = ContactReturns()

    static func operation(once: String) -> String { "agent.return:" + once }

    static func oweDelivery(_ happening: Happening, dataRoot: URL, error: any Error) async {
        await RepairOwed.owe(dataRoot, id: happening.id, kind: .message,
            evidence: [.init(source: "agents/conversations", id: String(happening.subject.dropFirst("conversation:".count)))],
            operation: operation(once: happening.once), owner: "agents/conversations.json",
            words: "Delivery news is still owed: " + error.localizedDescription,
            lever: "Repair this send's named evidence, then publish its committed acceptance; do not resend the note.").value
    }

    func confirm(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool = false) async throws -> Bool {
        guard let saved = try await ExperienceStore.at(dataRoot).experience(happening.id) else { return false }
        let expected = try routed(happening, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt)
        try await settleReturn(expected, saved: saved, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt)
        return true
    }

    private func routed(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool) throws -> Happening {
        var happening = happening
        let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
        if deliveryReceipt {
            guard let kind = conversations.kind(happening.route) else {
                throw AgentConversationStore.Failure(message: "The delivery receipt's sending conversation is unavailable; restore its session record.")
            }
            if kind == .agent { happening.route = nil }
        }
        if conversations.isHelper(happening.route) { happening.route = nil }
        if deliveryReceipt, happening.route == nil { happening.settled = true }
        return happening
    }

    private func settleReturn(_ happening: Happening, saved: Experience, dataRoot: URL, deliveryReceipt: Bool) async throws {
        guard saved.kind == .happening, let recorded = saved.happening, recorded.once == happening.once,
              recorded.kind == happening.kind, recorded.door == happening.door,
              recorded.subject == happening.subject, recorded.peers == happening.peers, recorded.elevated == happening.elevated else {
            throw ExperienceStore.LawError.reused(happening.id)
        }
        let operation = Self.operation(once: happening.once)
        let evidence = Experience.Ref(source: "experience", id: happening.id)
        try await RepairOwed.settleChecked(dataRoot, operation: operation, owner: "conversation destination", evidence: evidence)
        if deliveryReceipt {
            try await RepairOwed.settleChecked(dataRoot, operation: operation, owner: "agents/conversations.json", evidence: evidence)
        }
    }

    func post(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool = false) async -> Bool {
        let expected: Happening
        do { expected = try routed(happening, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt) }
        catch {
            await RepairOwed.owe(dataRoot, id: happening.id, kind: .message,
                evidence: [.init(source: "agents/conversations", id: String(happening.subject.dropFirst("conversation:".count)))],
                operation: Self.operation(once: happening.once), owner: "conversation destination",
                words: "Contact return \(happening.once) is still owed: " + error.localizedDescription,
                lever: "Repair the named conversation's session evidence, then publish its retained news; do not resend the message.").value
            return false
        }
        do {
            let store = ExperienceStore.at(dataRoot)
            let saved: Experience
            if let committed = try await store.experience(expected.id) { saved = committed }
            else {
                try await Attention.postChecked(expected, dataRoot: dataRoot)
                guard let committed = try await store.experience(expected.id) else {
                    throw ExperienceStore.LawError.unknown(expected.id)
                }
                saved = committed
            }
            try await settleReturn(expected, saved: saved, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt)
            return true
        } catch {
            if deliveryReceipt { await Self.oweDelivery(expected, dataRoot: dataRoot, error: error) }
            nativeLog("Contact return %@ is still owed: %@", expected.once, error.localizedDescription)
            return false
        }
    }
}
