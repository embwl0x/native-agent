import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `StudioActions+Studio.swift` | Register canon, journal, recall and shelf actions |

extension StudioActions {
    static let studioActions: [ActionDescriptor] = {
        [
            ActionDescriptor(StudioConsultArgs.self, name: "studio_consult", answers: ConsultEntry.self,
                run: { context, input in
                    try await context.client.impl_studio_consult(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Ask my own taste a question; files a consult against it: real work, a real question, no suggested answer. Give artifact_refs (actual \
                    files/URLs: images, page, build, cut) and/or description, available portion and question. Include \
                    project_context/stage/constraints/prior_discussion only when relevant. Without artifact_refs, description_only must be true: \
                    concepts/briefs can be critiqued but never journaled as encounters. Writes only a consult envelope; no journal write/retrieval \
                    or decision. Journal it later if worth keeping.
                    """
            ),
            ActionDescriptor(StudioConsultReadArgs.self, name: "studio_consult_read", answers: ConsultEntry.self,
                run: { context, input in
                    try await context.client.impl_studio_consult_read(input: input)
                }, toolClass: .read,
                description: "Read a filed consult verbatim. Read-only."
            ),
            ActionDescriptor(StudioShelfReadArgs.self, name: "studio_shelf_read", answers: ShelfReading.self,
                run: { context, input in
                    await context.client.impl_studio_shelf(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read my private shelf; up to \(StudioWorkingShelf.capacity) ordered selections with exact sentences, limitations and intact \
                    work refs. Open the work explicitly to see it.
                    """
            ),
            ActionDescriptor(StudioShelfSetArgs.self, name: "studio_shelf_set", answers: ReceiptAnswer.self,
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
                    Change my private shelf; the complete ordered slots list (at most \(StudioWorkingShelf.capacity) distinct entries). \
                    Remove, reorder or empty with []. This writes only the shelf. Use an exact selected_sentence from \
                    \(StudioWorkingShelf.quoteFields.joined(separator: " or ")). \
                    Limitation defaults to \(StudioWorkingShelf.defaultLimitation). Invalid input refuses the whole replacement.
                    """
            ),
            ActionDescriptor(StudioJournalArgs.self, name: "studio_journal", answers: JournalFiled.self,
                run: { context, input in
                    try await context.client.impl_studio_journal(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Write in the Studio journal; one encounter and my honest judgment. Read existing entries with studio.recall. In response, use \
                    your own words; other fields describe what/how you met. Additive: \
                    no tool can edit/delete earlier entries. Changed judgments become new entries linked by relations \
                    (\(StudioRelationKind.argumentValues.joined(separator: "/"))), preserving both. Wrong facts use additive studio.amend. Originals \
                    stay visible, struck through. stance.kind=abstained permits omitting response. The optional reason goes in stance.reason. \
                    origin.kind=consult requires origin.ref; description_only consults cannot be encounters. Rating/score/confidence/sentiment \
                    fields are errors, never silently dropped. Server stamps id and recorded_at.
                    """
            ),
            ActionDescriptor(StudioJournalAmendArgs.self, name: "studio_journal_amend", answers: JournalFiled.self,
                run: { context, input in
                    try await context.client.impl_studio_journal_amend(turn: context.turn, input: input, surface: context.surface)
                },
                toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Correct a Studio journal entry; appends to an existing one for a wrong fact/detail with no new encounter; never edit/delete its line. supersedes \
                    must quote its response verbatim: that passage stays visible, struck through, beside correction/date/reason. Without \
                    supersedes, append a dated correction block. Every read shows the correction. Changed judgments require a new studio.journal \
                    encounter linked by relations (revises/contradicts), preserving both. Cannot change work, stance, refs, tags or dates.
                    """
            ),
            ActionDescriptor(StudioRecallArgs.self, name: "studio_recall", answers: JournalRecall.self,
                run: { context, input in
                    try await context.client.impl_studio_recall(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read my Studio journal with open canon choices. My creative notebook, newest first. Filters combine with AND. Free text includes the response.
                    """
            ),
        ] + dreamActions + [
            ActionDescriptor(StudioCanonArgs.self, name: "studio_canon", answers: CanonReading.self,
                run: { context, input in
                    try await context.client.impl_studio_canon(input: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read my canon, anti-canon and proposals I alone decide or leave open. Read the evidence in studio.recall.
                    """
            ),
            ActionDescriptor(StudioCanonResolveArgs.self, name: "studio_canon_resolve", answers: CanonResolved.self,
                preflight: { context, _ in
                    guard case .failure(let refusal) = StudioCanonSeatGate.liveTurnProvenance(turn: context.turn, dispatchSurface: context.surface)
                    else { return nil }
                    return .object(["status": .string("refused"), "refusal": .string(refusal.rawValue),
                        "reason": .string("\(context.tool): \(refusal.spoken). Only I decide my canon in a live turn.")])
                },
                run: { context, input in
                    try await context.client.impl_studio_canon_resolve(turn: context.turn, input: input, surface: context.surface)
                }, toolClass: .write,
                description: """
                    Only I decide my canon or leave it open. Approve a promotion to canon or anti_canon, or a demotion to remove a work. \
                    Deny to keep membership unchanged.
                    """
            ),
        ]
    }()
}
