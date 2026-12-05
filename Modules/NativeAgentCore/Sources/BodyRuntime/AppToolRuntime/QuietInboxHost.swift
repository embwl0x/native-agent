import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QuietInboxHost.swift` | Mounted Inbox interface for checked reads and actions |

@MainActor public protocol QuietInboxHost: QuietToolHost {
    var inboxDataRoot: URL { get }
    var interactionSource: String { get }
    func interactionForInboxItem(_ id: String, dataRoot: URL) async throws -> InlineInteraction?
    func readInbox() async throws -> [InboxItemRecord]
    func inboxPresentation(_ item: InboxItemRecord) -> (hidden: Bool, linkedApproval: Bool, actions: [InboxActionRecord])
    func performInboxAction(_ id: String, action: String, quiet: Bool, dataRootOverride: URL?, turn: Turn) async throws
    func withdrawApproval(id: String, decidedBy: String) async throws
    func resolveApproval(id: String, decision: String, provenance: ApprovalResolutionProvenance) async throws -> ApprovalRecord
    func refreshInboxSurfaces() async
    func inboxActDescription(_ item: InboxItemRecord, action: String) -> String
}
