import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+MemoryGroup.swift` | Memory action declarations |

extension AppActions {
    static func memoryGroup() throws -> [AppAction] {
        try [
        .fold("recall_memory", "memories", "Recall memories. For journals use studio.recall",
              ways: [.init("search", ["query"]), .init("page", ["memory_id"])],
              subject: ["memory_id"], read: true, brief: "For journal entries use studio.recall", advisory: true),
        .fold("commit_memory", "memories", versionExempt: true, answer: ["id"],
              whole: ["id": [:]]),
        .fold("memory_proposals_pending", "memories", read: true),
        .fold("memory_proposal_review", "memories"),
        .fold("forget_memory", "memories", irreversible: true),
        .fold("search_kg", "memories", read: true),
        .fold("scratchpad_read", "chat", read: true),
        ]
    }
}
