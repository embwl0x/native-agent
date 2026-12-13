import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ProposalRecord+Stored.swift` | Converts stored proposal rows into proposal records |

public extension ProposalRecord {
    init(stored p: StoredProposal) {
        self.init(
            id: p.id,
            content: p.content,
            personaId: p.personaId,
            source: p.source,
            status: p.status,
            createdAt: p.stagedAt,
            resolvedAt: p.resolvedAt,
            rejectionReason: p.rejectionReason,
            metadata: p.metadata
        )
    }
}
