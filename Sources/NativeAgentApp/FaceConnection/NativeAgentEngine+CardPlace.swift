import BodyRuntime
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+CardPlace.swift` | `cardPlace`: the conversation and the very row where a request or a card stands, nil where it has none of its own and reads in the Inbox; a press on a card and a press on its notification land by it |

extension NativeAgentEngine {
    @MainActor
    func cardPlace(_ id: String) async throws -> (session: String, row: String)? {
        let owner = ForPerson.at(dataRoot)
        var matter = try await owner.matter(id)
        if matter == nil, !id.hasPrefix("interaction:") { matter = try await owner.matter("interaction:" + id) }
        let filed = matter == nil ? id : matter?.evidence.first { $0.source == Matter.approvals }?.id
        var approval: ApprovalRecord?
        if let filed { approval = try await waiting.current().approvals.get().first { $0.id == filed } }
        guard matter != nil || approval != nil else {
            throw PartCallError(code: "card_unavailable", message: "This card is no longer kept, so it has no conversation to open.")
        }
        var stands = WaitingList.conversation(of: matter, approval: approval)
        if stands == nil, let matter, case .conversation(let thread)? = ForPerson.thread(matter) { stands = thread }
        guard let session = stands else { return nil }
        let row: String?
        if let approval {
            row = try await transcripts.loadMessages(sessionId: session)
                .last { $0.metadata?.isPendingApproval == true && $0.metadata?.approvalId == approval.id }?.id
        } else if let card = matter?.id, card.hasPrefix("interaction:") {
            row = try await interactions.checkedInteractionsByRow(sessionID: session).get()
                .first { "interaction:" + $0.interaction.id == card }?.rowID
        } else { row = nil }
        return row.map { (session, $0) }
    }
}
