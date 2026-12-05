import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactReturns.swift` | Returned contact happening publication and retained evidence locators. |

actor ContactReturns {
    static let shared = ContactReturns()
    /// A helper conversation cannot receive an agent turn that speaks as the helper.
    func post(_ happening: Happening, dataRoot: URL, deliveryReceipt: Bool = false) async {
        var happening = happening
        do {
            let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
            if deliveryReceipt {
                guard let kind = conversations.kind(happening.route) else {
                    throw AgentConversationStore.Failure(message: "The delivery receipt's sending conversation is unavailable; restore its session record.")
                }
                // A receipt for the agent's answer goes to the agent's own stream, never back to the contact as a new question.
                if kind == .agent { happening.route = nil }
            }
            if conversations.isHelper(happening.route) { happening.route = nil }
        } catch {
            await RepairOwed.owe(dataRoot, id: happening.id, kind: .message,
                evidence: [.init(source: "agents/conversations", id: String(happening.subject.dropFirst("conversation:".count)))],
                operation: "agent.return:" + happening.once, owner: "conversation destination",
                words: "Contact return \(happening.once) is still owed: " + error.localizedDescription,
                lever: "Repair the named conversation's session evidence, then publish its retained news; do not resend the message.").value
            return
        }
        await Attention.post(happening, dataRoot: dataRoot).value
    }
}
