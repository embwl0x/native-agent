import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MemoryActions+Memory.swift` | Register recall, commit, graph and proposal actions |

extension MemoryActions {
    static let memoryReadActions: [ActionDescriptor] = {
        [
            ActionDescriptor(RecallMemoryArgs.self, name: "recall_memory", answers: RecallAnswer.self,
                run: { context, input in
                    try await context.client.impl_recall_memory(turn: context.turn, input: input, surface: context.surface, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    Search by query (optional k). I group close_to hits with the nearest match. Check dates and evidence before relying on a hit. \
                    ended marks a past memory. Open history with context.expand. Follow read_more for more matches or a shortened hit’s full text. \
                    Use memory_id alone for the words and recorded evidence, if any. Follow read_more with expected_content_sha256 for the same \
                    version. On record_changed restart at offset 0. A replaced memory names the current one in replaced_by and counts \
                    changes_to_current through up to 32 disclosed links.
                    """
            ),
            ActionDescriptor(SearchKGArgs.self, name: "search_kg", answers: GraphAnswer.self,
                run: { context, input in
                    try await context.client.impl_search_kg(input: input, surface: context.surface, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    Search the knowledge graph by query, including part of a person's name or handle. Filter by type and since. \
                    Browse with filters alone. Omit all arguments for an overview. Open entity_id for neighbors and edges, memory_id in memory.recall for evidence.
                    """
            ),
        ]
    }()

    static let memoryWriteActions: [ActionDescriptor] = {
        [
            ActionDescriptor(CommitMemoryArgs.self, name: "commit_memory", answers: MemorySaved.self,
                run: { context, input in
                    try await context.client.impl_commit_memory(turn: context.turn, invocation: context.invocation, input: input)
                }, toolClass: .write, capabilities: [.memoryWrite, .toolCall],
                description: """
                    Save a fact, decision, preference or verified link between names and handles. Put current terms first. \
                    For a changed agreement, recall existing rules and name replaced ids in supersedes. A preference, \
                    instruction or correction names in context_topics when it applies, so it is brought in when that situation recurs (a bounded \
                    few a turn; a preference or instruction needs two distinct named topics or a named topic of several words, and a message \
                    close to its words only lets it compete); it grants no authority. An agreement with no saved topics comes to mind when a message comes close to its own words. \
                    An agreement that replaces others with the same disclosure takes their context_topics, and any replacement their plan date, unless it names its own. text is the thing itself: omit metadata preambles, but keep dates that are part of the fact or \
                    decision. Save one telling with provenance and provenance_by, or use roots to keep each peer's contribution separately. \
                    Saving the same words in the same disclosure scope with matching validity adds provenance, including for explicitly dated past facts. \
                    An explicit corrects retires the named memory when its replacement is admitted, even when the words match. \
                    My own past brought from a backup or another app is its own: save each memory with since, its kind \
                    and provenance=remembered. Restate one already held with memory.rewrite (roots).
                    """
            ),
        ]
    }()

    static let memoryReviewActions: [ActionDescriptor] = {
        [
            ActionDescriptor(MemoryProposalsPendingArgs.self, name: "memory_proposals_pending", answers: MemoryProposalsAnswer.self,
                run: { context, input in
                    try await context.client.impl_memory_proposals_pending(input: input, surface: context.surface, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    See what is waiting for the user's review before it goes into memory. The Memories page shows the same proposals, including facts from \
                    an untrusted peer and facts left for review. Accept them with memory.review. Set status to rejected for proposals already let go, with \
                    their reasons. Read-only, newest first.
                    """
            ),
            ActionDescriptor(MemoryProposalReviewArgs.self, name: "memory_proposal_review", answers: ProposalDecision.self,
                run: { context, input in
                    try await context.client.impl_memory_proposal_review(turn: context.turn, invocation: context.invocation, input: input, surface: context.surface)
                },
                toolClass: .write, capabilities: [.memoryWrite, .toolCall],
                description: """
                    Decide one memory proposal waiting on review (keep or let go, as the Memories page does). Accept and it becomes a memory you \
                    can recall; reject and it is gone, with the reason kept so the same one is not offered again. Reword a kept one with \
                    memory.rewrite.
                    """
            ),
            ActionDescriptor(ForgetMemoryArgs.self, name: "forget_memory", answers: MemoryEntry.self,
                run: { context, input in
                    try await context.client.impl_forget_memory(input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.memoryWrite, .toolCall],
                description: "Forget a memory, case or spacing variants and matching proposals. Refuse repeats. For a learned presentation, clear its evidence and behavior."
            ),
        ]
    }()
}
