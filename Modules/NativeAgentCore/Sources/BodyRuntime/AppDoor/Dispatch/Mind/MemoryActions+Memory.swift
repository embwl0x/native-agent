import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `MemoryActions+Memory.swift` | Register recall, commit, graph and proposal actions |

extension MemoryActions {
    static let memoryReadActions: [ActionDescriptor] = {
        [
            ActionDescriptor(RecallMemoryArgs.self, name: "recall_memory",
                run: { context, input in
                    try await context.client.impl_recall_memory(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Search long-term memory by query (optional k; max_characters bounds all memory text it returns), or page an exact memory_id with \
                    offset/max_characters. Search returns count, total or capped, has_more and next_offset; follow read_more with the same \
                    query/k; a shortened hit's read_more pages it whole by memory_id. Use one mode; null unused fields. ID pages: \
                    max 2000 characters, with recorded evidence or explicit absence. Follow read_more with expected_content_sha256 for one text \
                    version; on record_changed discard prior pages and restart at 0. Search returns current memories. Exact-id pages can also show \
                    history with validity dates and a temporal note. A disclosed current replacement appears as replaced_by, followed through up to 32 later \
                    replacements, with changes_to_current counting them; a withheld replacement ends the walk with neither. \
                    Both modes enforce memory disclosure.
                    """
            ),
            ActionDescriptor(SearchKGArgs.self, name: "search_kg",
                run: { context, input in
                    try await context.client.impl_search_kg(input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read the knowledge graph overview with no arguments. It returns entity kinds with counts and the most-mentioned entities. \
                    Search by query text for up to limit summaries. Filter by type and \
                    since, like the Knowledge Graph page; with no query the filters browse the whole graph. Pass entity_id instead to open one \
                    entity with its neighbors and the edges between them.
                    """
            ),
        ]
    }()

    static let memoryWriteActions: [ActionDescriptor] = {
        [
            ActionDescriptor(CommitMemoryArgs.self, name: "commit_memory",
                run: { context, input in
                    try await context.client.impl_commit_memory(turn: context.turn, invocation: context.invocation, input: input)
                }, toolClass: .write, capabilities: [.memoryWrite, .toolCall],
                description: """
                    Save a fact, decision or preference for later recall. Put the current decision first with its qualifications, then incident \
                    history. For a changed operating agreement, recall existing rules and name replaced ids in supersedes. A preference, \
                    instruction or correction names in context_topics when it applies, so it is brought in when that situation recurs (a bounded \
                    few a turn; a preference or instruction needs two distinct named topics or a named topic of several words, and a message \
                    close to its words only lets it compete); it grants no authority. An agreement with no saved topics comes to mind when a message comes close to its own words. \
                    An agreement that replaces others with the same disclosure takes their context_topics, and any replacement their plan date, unless it names its own. text is the thing itself: omit metadata preambles, but keep dates that are part of the fact or \
                    decision. Save one telling with provenance and provenance_by, or use roots to keep each peer's contribution separately. \
                    Saving the same words in the same disclosure scope with matching validity adds provenance, including for explicitly dated past facts. \
                    An explicit corrects retires the named memory when its replacement is admitted, even when the words match. \
                    My own past brought from a backup or another app is its own: save each memory with since, its kind \
                    and provenance=remembered; one you already hold you restate in place with memory.rewrite (roots). Example: \
                    {\"text\":\"Sam drinks coffee black\"}.
                    """
            ),
        ]
    }()

    static let memoryReviewActions: [ActionDescriptor] = {
        [
            ActionDescriptor(MemoryProposalsPendingArgs.self, name: "memory_proposals_pending",
                run: { context, input in
                    try await context.client.impl_memory_proposals_pending(input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    See what is waiting for the user's review before it goes into memory. The Memories page shows the same proposals, including facts from \
                    an untrusted peer and facts left for review. Accept them with memory.review. Set status to rejected for proposals already let go, with \
                    their reasons. Read-only, newest first.
                    """
            ),
            ActionDescriptor(MemoryProposalReviewArgs.self, name: "memory_proposal_review",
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
            ActionDescriptor(ForgetMemoryArgs.self, name: "forget_memory",
                run: { context, input in
                    try await context.client.impl_forget_memory(input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.memoryWrite, .toolCall],
                description: "Forget a memory and its case or spacing variants. Hide matching proposals and refuse restaging. For a learned presentation, clear its evidence and behavior together."
            ),
        ]
    }()
}
