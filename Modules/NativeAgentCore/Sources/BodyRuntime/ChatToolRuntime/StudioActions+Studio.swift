import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `StudioActions+Studio.swift` | Register canon, journal, recall and shelf actions |

extension StudioActions {
    static let studioActions: [ActionDescriptor] = {
        [
            ActionDescriptor(StudioConsultArgs.self, name: "studio_consult",
                run: { context, input in
                    try await context.client.impl_studio_consult(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    File a consult against my developed taste: real work, a real question, no suggested answer. Give artifact_refs (actual \
                    files/URLs: images, page, build, cut) and/or description, available portion and question. Include \
                    project_context/stage/constraints/prior_discussion only when relevant. Without artifact_refs, description_only must be true: \
                    concepts/briefs can be critiqued but never journaled as encounters. Writes only a consult envelope; no journal write/retrieval \
                    or decision. Returns stable consult_id for studio.consult_read and deliberate later journaling if worth keeping.
                    """
            ),
            ActionDescriptor(StudioConsultReadArgs.self, name: "studio_consult_read",
                run: { context, input in
                    try await context.client.impl_studio_consult_read(input: input)
                }, toolClass: .read,
                description: "Read a filed consult verbatim: artifact refs, question, context and description-only status. Read-only."
            ),
            ActionDescriptor(StudioShelfReadArgs.self, name: "studio_shelf_read",
                run: { context, input in
                    await context.client.impl_studio_shelf(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Explicitly read the private working shelf: up to three ordered journal selections with exact sentences, limitations and intact \
                    work refs. No pictures are opened. Open the work explicitly to see it.
                    """
            ),
            ActionDescriptor(StudioShelfSetArgs.self, name: "studio_shelf_set",
                preflight: { context, input in
                    let result = await context.client.impl_studio_shelf_set(turn: context.turn, input: input, surface: context.surface, preview: true)
                    let reply = ToolResult(result)
                    if case .object(let fields) = result,
                       !(reply.said("would") && reply.status == fields["status"]?.stringValue) { return reply.payload }
                    return nil
                },
                run: { context, input in
                    await context.client.impl_studio_shelf_set(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Replace the private working shelf with the complete ordered slots list (at most three distinct entries). Remove, reorder or \
                    empty with []. Changes only the shelf, never the journal or canon. selected_sentence must exist verbatim in the journal \
                    response (or quote_field stance.reason). Limitation defaults to Not yet tested. Invalid input refuses the whole replacement.
                    """
            ),
            ActionDescriptor(StudioJournalArgs.self, name: "studio_journal",
                run: { context, input in
                    try await context.client.impl_studio_journal(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Write one encounter and my honest judgment in the Studio journal. Read existing entries with studio.recall. In response, use \
                    your own words; other fields describe what/how you met. Additive: \
                    no tool can edit/delete earlier entries. Changed judgments become new entries linked by relations \
                    (revises/contradicts/deepens/echoes), preserving both. Wrong facts use additive studio.amend: originals stay visible, struck \
                    through. Verdicts are optional: stance.kind=abstained alone permits omitting response; optional reason in stance.reason. \
                    origin.kind=consult requires origin.ref; description_only consults cannot be encounters. Rating/score/confidence/sentiment \
                    fields are errors, never silently dropped. Server stamps id and recorded_at.
                    """
            ),
            ActionDescriptor(StudioJournalAmendArgs.self, name: "studio_journal_amend",
                run: { context, input in
                    try await context.client.impl_studio_journal_amend(turn: context.turn, input: input, surface: context.surface)
                },
                toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Append a correction to an existing entry for a wrong fact/detail with no new encounter; never edit/delete its line. supersedes \
                    must quote its response verbatim: that passage stays visible, struck through, beside correction/date/reason. Without \
                    supersedes, append a dated correction block. Every read shows the correction. Changed judgments require a new studio.journal \
                    encounter linked by relations (revises/contradicts), preserving both. Cannot change work, stance, refs, tags or dates.
                    """
            ),
            ActionDescriptor(StudioRecallArgs.self, name: "studio_recall",
                run: { context, input in
                    try await context.client.impl_studio_recall(turn: context.turn, invocation: context.invocation, input: input)
                }, toolClass: .read,
                description: """
                    Read what's already in the Studio creative notebook and journal. Filter title/creator/medium/tag/relation or free text \
                    across the entry, including response; filters combine with AND. Returns verbatim entries newest first, capped by limit, with \
                    matched/has_more coverage. No relevance score/ranking. Read-only.
                    """
            ),
        ] + dreamActions + [
            // Canon proposals require three later echoes or a pointer pulled in live judgment; only the agent resolves them, never automatically.
            ActionDescriptor(StudioCanonArgs.self, name: "studio_canon",
                run: { context, input in
                    try await context.client.impl_studio_canon(input: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read the museum's canon, anti-canon and works awaiting the user's decision. Rows cite the journal entries arguing for them; pull \
                    these with studio.recall before deciding. Binary membership, no ranking/score; reasons live in entries. Read-only.
                    """
            ),
            ActionDescriptor(StudioCanonResolveArgs.self, name: "studio_canon_resolve",
                preflight: { context, _ in
                    guard case .failure(let refusal) = StudioCanonSeatGate.liveTurnProvenance(turn: context.turn, dispatchSurface: context.surface)
                    else { return nil }
                    return .object(["status": .string("refused"), "refusal": .string(refusal.rawValue),
                        "reason": .string("\(context.tool): \(refusal.spoken). It is done from inside your own conversation, in your own turn.")])
                },
                run: { context, input in
                    try await context.client.impl_studio_canon_resolve(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .write,
                description: """
                    Decide a proposal after reading studio.canon evidence. Only you resolve it here; no user-surface resolution or automatic \
                    canonization. Approve promote adds canon/anti_canon (work you revisit to say no); approve demote removes a canon work gone \
                    silent. Deny records the decision without changing canon. Journal entries and graph stay untouched.
                    """
            ),
        ]
    }()
}
