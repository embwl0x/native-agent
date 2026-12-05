import NativeAgentShared
import MindCore
// Blueprint: | `MemoryProposalRecord+Mobile.swift` | Encode memory proposals for the phone |

// Phone timestamp fields project `createdAt`; they are not independent historical facts, and `resolved_at` remains unset.
extension MemoryProposalRecord {
    public init(_ proposal: ProposalRecord) {
        self.init(id: proposal.id, text: proposal.content,
                  supportingSessionIds: proposal.evidence.sessionIDs,
                  recurrenceCount: proposal.evidence.recurrenceCount, status: proposal.status,
                  createdAt: proposal.createdAt, rejectionReason: proposal.rejectionReason,
                  evidenceError: proposal.evidence.error)
    }
}
