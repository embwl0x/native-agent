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
            ActionDescriptor(DeskReadArgs.self, name: "desk_read", answers: Either<DeskReading, QueueList>.self,
                run: { context, input in
                    try await context.client.impl_desk_read(input: input, turn: context.turn, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    Read the durable Desk in items. Numbers are permanent. With handle, the live item is in record, with children, notes and \
                    linked_evidence alongside. limit (default 25, maximum 100) and offset page items or children. total and has_more describe \
                    that list. sort changes order only. query searches \
                    title/summary/project/alias/handle, notes and step words, across the full live store. Use query "my queue" to list \
                    MY QUEUE, what I promised or still owe the user. Use waiting_on_user:true to list only live Desk and MY QUEUE items waiting on the user. include_archived appends \
                    closed-out archived items. Read-only.
                    """
            ),
            ActionDescriptor(DeskAddItemArgs.self, name: "desk_add_item", answers: DeskAdded.self,
                run: { context, input in
                    try await context.client.impl_desk_add_item(input: input, turn: context.turn, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    File work with an optional note. kind=\(DeskAddItemArgs.kinds.joined(separator: "|")). Unassigned work returns in my free time. \
                    Delegate with assignee and lane_of. Matching open work returns disposition=existing. Use allow_duplicate only for intentional duplicates.
                    """
            ),
            ActionDescriptor(DeskSetStatusArgs.self, name: "desk_set_status", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_set_status(invocation: context.invocation, turn: context.turn, input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Change a Desk item's status: \(DeskSetStatusArgs.statuses.joined(separator: "|")). Waiting on anyone or anything is desk.wait. \
                    Fresh canonical evidence resolving the exact tracked defect/outcome requires updating that item in the same turn. Never close \
                    from fuzzy titles, execution completion alone or unattributed commits. blocked, with its blocked_reason, is for an item \
                    handed to someone else or one that already has blockers. Delegation assignments/updates include assignee and lane_of; omitted metadata \
                    stays unchanged. done on work with an aim says what desk.close says. Report concrete batch progress as progress={done,total,note?}; omit when unknown, never invent 0%.
                    """
            ),
            ActionDescriptor(DeskWaitArgs.self, name: "desk_wait", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_wait(invocation: context.invocation, turn: context.turn, surface: context.surface,
                                                             input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set the next move on any open Desk item or queue step. on:"agent" hands ordinary work back to me in my free time; work the user \
                    stopped goes on only by what they said after the Stop. \
                    Bound habits, fixed speech, rhythms, cards and independent dependencies keep their conditions. on:"owner" holds for the user's \
                    answer (put the question in note). Review their next message and hand back only if answered. A contact or \
                    conversation waits for its next message. A Desk handle/number, experience id or list waits for settlement. \
                    Wait on thread.wait_on for one send. A held send settles on the contact's reply naming it or my withdrawal. \
                    on can name a cause: \(DeskStep.CausalWait.Trigger.forms). I return when it arrives and the item can move. \
                    queue.update {id, wait_for:null} clears it. \
                    A wait no row can answer is refused: ask the user, or let the work go with the reason. \
                    Unknown identifier-shaped inputs are refused.
                    """
            ),
            ActionDescriptor(DeskUpdateItemArgs.self, name: "desk_update_item", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_update_item(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Update a Desk item's title and/or summary. Provide at least one of title/summary. A queued step's own words change with queue.update {id, text}. Desk has no priority field; offer a \
                    searchable tag in summary and use desk.read query to find it.
                    """
            ),
            ActionDescriptor(DeskNoteArgs.self, name: "desk_note", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_note(input: input, turn: context.turn)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: "Note on work or a reminder by number, handle or exact title. Keeps its timing."
            ),
            ActionDescriptor(DeskAddRefArgs.self, name: "desk_add_ref", answers: DeskReceipt.self,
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
            ActionDescriptor(DeskSetCadenceArgs.self, name: "desk_set_cadence", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_set_cadence(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set how often you refresh a Desk item. mode: \(CadenceMode.names.joined(separator: " | ")). Optionally set \
                    interval, stale_after, and refresh_sources (comma-separated).
                    """
            ),
            ActionDescriptor(DeskSetNotifyArgs.self, name: "desk_set_notify", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_set_notify(input: input, turn: context.turn)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Set when a Desk item should surface to the user. level: \(NotifyLevel.names.joined(separator: " | ")). Optionally set on (comma-separated \
                    triggers: \(NotifyPolicy.triggerNames.joined(separator: " | "))) and a cooldown. \
                    Use \(NotifyPolicy.explicitTrigger) alone for a one-time announcement.
                    """
            ),
            ActionDescriptor(DeskCloseArgs.self, name: "desk_close", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_close(turn: context.turn, input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Close a Desk item; an exact one, with reason: the user's explicit instruction to close or mark it done, or a fresh canonical \
                    commit/receipt/observed result proving its tracked outcome. The user's explicit instruction is sufficient even if earlier \
                    notes say work remains; give why in reason, without claiming the underlying work happened. Otherwise reason must \
                    name the specific commit/receipt/observed result; \
                    never use fuzzy title matches, execution completion alone or unattributed commits. Closing work with an aim, \
                    its answer and row say what this turn made of it and has not opened since. A step on my own list closes here too. Requests done (canceled if canceled=true). \
                    A retained result from a delivered once-habit on the unchanged step can set done with its saved outcome.
                    """
            ),
            ActionDescriptor(DeskBlockedOnArgs.self, name: "desk_blocked_on", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_blocked_on(input: input, state: context.deskState!)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Change what a Desk item is blocked on; blocked_on takes CSV numbers (\"2,3.1\") or handles; empty clears. These are edges: \
                    closing or cancelling a blocker automatically readies every waiting item, without a follow-up call. Refuses unknown \
                    blockers, self-blocking and dependency cycles.
                    """
            ),
            ActionDescriptor(DeskDeferArgs.self, name: "desk_defer", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_defer(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Put off a Desk item (defer, postpone, push back, snooze) until yyyy-MM-dd or an ISO timestamp: stays on the desk, never \"next up\" or \
                    stale-flagged until then. Empty until clears.
                    """
            ),
            ActionDescriptor(DeskNagControlArgs.self, name: "desk_nag_control", answers: DeskNagAnswer.self,
                run: { context, input in
                    try await context.client.impl_desk_nag_control(turn: context.turn, invocation: context.invocation, input: input, surface: context.surface)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Change Desk reminders; only from the user’s intent. Default off; a scope nags only while the global switch is on. \
                    enable/disable changes global or scoped switches; mute keeps tracking (until omitted: indefinite); unmute re-arms each item’s \
                    one nag for a new window and returns intervening drift; proposal returns the notify loop’s current proposal without changing \
                    Desk or reminder settings or delivering notifications; status/read reports config. A nag requires staleness plus an underlying \
                    change (blocker cleared, deferral elapsed, or movement while stale), once per item per window, digest only, never urgent.
                    """
            ),
            ActionDescriptor(DeskWorkLogArgs.self, name: "desk_work_log", answers: DeskReceipt.self,
                run: { context, input in
                    try await context.client.impl_desk_work_log(input: input)
                }, toolClass: .write, capabilities: [.ledgerWrite, .toolCall],
                description: """
                    Add a short work note to a Desk item: what I did and learned this session. Required: handle and nonblank receipt. \
                    Pursuits save a work receipt; ordinary items save the same text as a note. Example for item 1 from desk.read: \
                    {\"handle\":\"1\",\"receipt\":\"Reviewed the notes and recorded the next step.\"}.
                    """
            ),
        ]
    }()
}
