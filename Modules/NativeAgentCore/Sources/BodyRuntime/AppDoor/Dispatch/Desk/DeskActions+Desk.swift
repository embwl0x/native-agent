import NativeAgentCore
import DeskCore
import PersistenceCore
import MindCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `DeskActions+Desk.swift` | Register Desk work and board actions |

extension DeskActions {
    static let deskActions: [ActionDescriptor] = {
        [
            ActionDescriptor(DeskReadArgs.self, name: "desk_read",
                run: { context, input in
                    try await context.client.impl_desk_read(input: input)
                }, toolClass: .read,
                description: """
                    Read the durable Desk in items. Numbers are permanent. With handle, the live item is in record, with children, notes and \
                    linked_evidence alongside. limit (default 25, maximum 100) and offset page items or children. total and has_more describe \
                    that list. sort changes order only. query searches \
                    title/summary/project/alias/handle, and a queued step's own words, across the full live store. Use query "my queue" to list \
                    MY QUEUE, what I promised or still owe the user. Use waiting_on_user:true to list only live Desk and MY QUEUE items waiting on the user. include_archived appends \
                    closed-out archived items. Read-only.
                    """
            ),
            ActionDescriptor(DeskAddItemArgs.self, name: "desk_add_item",
                run: { context, input in
                    try await context.client.impl_desk_add_item(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Add a Desk item: a short title; optional kind=\(DeskAddItemArgs.kinds.joined(separator: "|")), project bucket and parent nesting. \
                    Unassigned work returns in my free time. For delegation, set assignee and lane_of (coordinating Desk item) as fields, not prose. A live same-title/project/parent item returns \
                    disposition=existing; allow_duplicate=true is only for intentional equivalents. Returns status=ok, created, disposition, stable \
                    handle and view alias (\"2\", \"2.1\").
                    """
            ),
            ActionDescriptor(DeskSetStatusArgs.self, name: "desk_set_status",
                run: { context, input in
                    try await context.client.impl_desk_set_status(invocation: context.invocation, turn: context.turn, input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set Desk status: \(DeskSetStatusArgs.statuses.joined(separator: "|")) or 'waiting on <person>' (also available through desk.wait). \
                    Fresh canonical evidence resolving the exact tracked defect/outcome requires updating that item in the same turn. Never close \
                    from fuzzy titles, execution completion alone or unattributed commits. blocked requires a reason via blocked_reason, reason, or \
                    status='blocked: reason', and/or waiting_on. Delegation assignments/updates include assignee and lane_of; omitted metadata \
                    stays unchanged. Report concrete batch progress as progress={done,total,note?}; omit when unknown, never invent 0%. Returns \
                    refreshed alias, status and title.
                    """
            ),
            ActionDescriptor(DeskWaitArgs.self, name: "desk_wait",
                run: { context, input in
                    try await context.client.impl_desk_wait(invocation: context.invocation, turn: context.turn, surface: context.surface,
                                                             input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set the next move on any open Desk item or queue step. on:"agent" hands ordinary work back to me in my free time. \
                    Bound habits, fixed speech, rhythms, cards and independent dependencies keep their conditions. on:"owner" holds for the user's \
                    answer (put the question in note). Review their next message and hand back only if answered. A name, sentence or \
                    conversation holds until handed back. on also accepts an observed Desk handle/number or experience id (card, \
                    message, delivery, repair); a list waits on those dependencies; such a wait is released by itself when what it names settles. \
                    To be told when a contact answers, wait on the wait_on id the send to them returned (thread.wait_on); a send held for a \
                    contact that collects its messages settles when the contact's message naming it answers it, or when you withdraw it. \
                    on can instead be one cause the item holds as its own wake: {at:"<ISO 8601 instant>"}, \
                    {happening:{kind,subject}} or {desk:"<desk.N>"}; the item stays open and comes back by itself when that cause arrives, \
                    or once it can move if the cause came while it was blocked. queue.update {id, wait_for:null} clears it. \
                    Unknown identifier-shaped inputs are refused.
                    """
            ),
            ActionDescriptor(DeskUpdateItemArgs.self, name: "desk_update_item",
                run: { context, input in
                    try await context.client.impl_desk_update_item(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Update a Desk item's title and/or summary. Provide at least one of title/summary. A queued step's own words change with queue.update {id, text}. Desk has no priority field; offer a \
                    searchable tag in summary and use desk.read query to find it.
                    """
            ),
            ActionDescriptor(DeskNoteArgs.self, name: "desk_note",
                run: { context, input in
                    if case .tap? = context.turn.personAct?.by { return try await context.client.impl_desk_note(input: input, byPerson: true, turn: context.turn) }
                    return try await context.client.impl_desk_note(input: input, byPerson: false, turn: context.turn)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: "Append a timestamped note to a Desk item — progress, context, a decision."
            ),
            ActionDescriptor(DeskAddRefArgs.self, name: "desk_add_ref",
                run: { context, input in
                    try await context.client.impl_desk_add_ref(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Attach a reference to a Desk item. ref_kind selects the shape and which fields apply: file (path[,line,label]) | commit \
                    (sha[,repo,label,status]) | gh_issue (repo,number[,title,status]) | gh_pr (repo,number[,title,status,checks]) | url \
                    (url[,title]) | agent (name[,handoff_id,session_id]) | approval (id[,status]) | trace (id[,trace_kind]) | note (text). \
                    A url of make:<ref> lays that made thing on the item as a piece, its title the label the Desk shows.
                    """
            ),
            ActionDescriptor(DeskSetCadenceArgs.self, name: "desk_set_cadence",
                run: { context, input in
                    try await context.client.impl_desk_set_cadence(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set how often you refresh a Desk item. mode: \(CadenceMode.names.joined(separator: " | ")). Optionally set \
                    interval, stale_after, and refresh_sources (comma-separated).
                    """
            ),
            ActionDescriptor(DeskSetNotifyArgs.self, name: "desk_set_notify",
                run: { context, input in
                    try await context.client.impl_desk_set_notify(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set when a Desk item should surface to the user. level: \(NotifyLevel.names.joined(separator: " | ")). Optionally set on (comma-separated \
                    triggers: \(NotifyPolicy.triggerNames.joined(separator: " | "))) and a cooldown. \
                    Use \(NotifyPolicy.explicitTrigger) alone for a one-time announcement.
                    """
            ),
            ActionDescriptor(DeskCloseArgs.self, name: "desk_close",
                run: { context, input in
                    try await context.client.impl_desk_close(turn: context.turn, input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Close an exact Desk item with reason: the user's explicit instruction to close or mark it done, or a fresh canonical \
                    commit/receipt/observed result proving its tracked outcome. The user's explicit instruction is sufficient even if earlier \
                    notes say work remains; put that instruction in reason without claiming the underlying work happened. Otherwise reason must \
                    name the specific commit/receipt/observed result; \
                    never use fuzzy title matches, execution completion alone or unattributed commits. Requests done (canceled if canceled=true). \
                    A retained result from a delivered once-habit on the unchanged step can set done with its saved outcome.
                    """
            ),
            ActionDescriptor(DeskBlockedOnArgs.self, name: "desk_blocked_on",
                run: { context, input in
                    try await context.client.impl_desk_blocked_on(input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Replace a Desk item's blockers with blocked_on CSV numbers (\"2,3.1\") or handles; empty clears. These are edges: \
                    closing or cancelling a blocker automatically readies every waiting item, without a follow-up call. Refuses unknown \
                    blockers, self-blocking and dependency cycles.
                    """
            ),
            ActionDescriptor(DeskDeferArgs.self, name: "desk_defer",
                run: { context, input in
                    try await context.client.impl_desk_defer(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Defer (postpone, push back, snooze) a Desk item until yyyy-MM-dd or an ISO timestamp: stays on the desk, never \"next up\" or \
                    stale-flagged until then. Empty until clears.
                    """
            ),
            ActionDescriptor(DeskNagControlArgs.self, name: "desk_nag_control",
                run: { context, input in
                    try await context.client.impl_desk_nag_control(turn: context.turn, invocation: context.invocation, input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Control Desk nagging only from the user’s intent. Default off; a scope nags only while the global switch is on. \
                    enable/disable changes global or scoped switches; mute keeps tracking (until omitted: indefinite); unmute re-arms each item’s \
                    one nag for a new window and returns intervening drift; proposal returns the notify loop’s current proposal without changing \
                    Desk or reminder settings or delivering notifications; status/read reports config. A nag requires staleness plus an underlying \
                    change (blocker cleared, deferral elapsed, or movement while stale), once per item per window, digest only, never urgent.
                    """
            ),
            ActionDescriptor(DeskWorkLogArgs.self, name: "desk_work_log",
                run: { context, input in
                    try await context.client.impl_desk_work_log(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Append a short work receipt to a Desk item: what I did and learned this session. Required: handle and nonblank receipt. \
                    Pursuits save a work receipt; ordinary items save the same text as a note. Example for item 1 from desk.read: \
                    {\"handle\":\"1\",\"receipt\":\"Reviewed the notes and recorded the next step.\"}.
                    """
            ),
        ]
    }()
}
