import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BotActions.swift` | Register standing helper and shelf actions |

enum BotActions {}

extension BotActions {
    static func standingBotActions(minimumInterval: TimeInterval?) -> [ActionDescriptor] {
        [
            ActionDescriptor(BotCreateArgs.self, name: "bot_create", answers: BotEntry.self,
                fields: BotCreateArgs.fields(minimumInterval: minimumInterval),
                preflight: { await $0.client.standingBotsArgumentRefusal($0, input: .create($1)) },
                run: { context, args in
                    try await context.client.impl_standingBots(context, .create(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Make a standing helper with its own persistent conversation. Required: name and brief. It follows Providers for Chat unless an \
                explicit provider/model/reasoning_effort choice pins it. bot.list include_models true shows connected choices. Optional schedule \
                accepts e.g. every 4 hours for a week. Omit for on demand. Without a time limit automatic work continues until stopped. \
                Use brief_agent_when for private reports to you. Creation saves the helper without running it. details true includes all \
                settings. Example: {\"name\":\"Research helper\",\"brief\":\"Summarize research when asked.\",\"schedule\":\"manual\"}.
                """),
            ActionDescriptor(BotUpdateArgs.self, name: "bot_update", answers: BotEntry.self,
                fields: BotUpdateArgs.fields(minimumInterval: minimumInterval),
                preflight: { await $0.client.standingBotsArgumentRefusal($0, input: .update($1)) },
                run: { context, args in
                    try await context.client.impl_standingBots(context, .update(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Change a helper; keeps it and its history. Set fields.brief_agent_when for private reports to you. Required: id and fields with at least one \
                changed setting; unused null fields are ignored. schedule accepts simple timing; intervals must meet Minimum cadence on the Bots \
                page (1–15 minutes; default 15). Model changes must form a valid provider/model/reasoning_effort choice. provider, reasoning_effort \
                and fast apply only to a pinned model; followers use Chat's values, and matching submitted values are no-ops with a note. details \
                true includes all saved settings. fields.notebook adds a note to the helper's notebook (an empty string clears it); only the \
                agent writes it this way. Example for an existing helper: {\"id\":\"Research helper\",\"fields\":{\"schedule\":\"manual\"}}.
                """),
            ActionDescriptor(BotLearnArgs.self, name: "bot_learn", answers: BotLearned.self,
                preflight: { await $0.client.standingBotsArgumentRefusal($0, input: .learn($1)) },
                run: { context, args in
                    try await context.client.impl_standingBots(context, .learn(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                description: """
                Keep a note in your own notebook while you work as a helper. Your notebook is in front of you every time you work, newest \
                notes kept: a note is asked to stay within 600 characters, and when the notebook passes 4000 the oldest whole note drops. Only a helper at \
                work keeps notes this way; the agent writes or clears a helper's notebook with bot.update fields.notebook. Example: {\"text\":\"The weekly figures are on the \
                second sheet, not the summary.\"}.
                """),
            ActionDescriptor(BotPauseArgs.self, name: "bot_pause", answers: BotEntry.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .pause(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Pause or resume scheduled turns using id and paused (true or false). A helper without a schedule refuses with effects none. This \
                does not cancel an in-flight run. Manual follow-ups and run once still work; resuming keeps the same context and saved replies. \
                details true includes all settings. Example: {\"id\":\"Research helper\",\"paused\":true}.
                """),
            ActionDescriptor(BotDeleteArgs.self, name: "bot_delete", answers: DetailAnswer.self,
                approvalReason: { root, _, input in ToolDispatcher.standingBotApprovalReason(input: input, dataRoot: root) },
                run: { context, args in
                    try await context.client.impl_standingBots(context, .delete(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Delete a helper using id (UUID or exact name) and stop future runs. Keep its definition and audit for owned run settlement, \
                conversation and saved replies. Example: {\"id\":\"Research helper\"}.
                """),
            ActionDescriptor(BotListArgs.self, name: "bot_list", answers: BotList.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .list(args))
                }, toolClass: .read, capabilities: [.externalSend, .notification, .safeRead, .toolCall], description: """
                See helpers by name, job, model, schedule, status, check counts and latest coverage. Optional id opens one exact helper. include_models true also \
                shows configured provider accounts with model IDs and supported Think levels, for choosing a helper model without searching \
                settings or introspecting Chat. It does not change any choice or test a service. details true includes full bot settings and each \
                helper's notebook.
                """),
            ActionDescriptor(BotRunOnceArgs.self, name: "bot_run_once", answers: BotRun.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .runOnce(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Queue the helper's standing job once using id, including while paused. Optional question gives this run its input without changing \
                the standing job. With automatic_return true, success or failure returns as one line with its bot.reply shelf reference in the \
                initiating conversation, through the peer reply-delivery path; do not poll or resend. Delivery needs no second model turn. Raw \
                calls outside a chat use the shelf. Example: {\"id\":\"Research helper\"}.
                """),
            ActionDescriptor(BotAskArgs.self, name: "bot_ask", answers: BotReply.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .ask(args))
                }, toolClass: .write, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall], description: """
                Talk to a helper; in its existing conversation, using id and question. Its current standing brief accompanies every turn; the \
                question does not change that standing job. Returns the reply under current Trust and the helper's chosen model and limits.
                """),
            ActionDescriptor(ShelfReadArgs.self, name: "shelf_read", answers: Either<BotReplies, AgentThread>.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .shelfRead(args))
                }, toolClass: .read, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Read saved replies newest first by default, including already read replies. sort accepts newest_first, oldest_first (or \
                another spelling of newest or oldest first) or oldest_unread; oldest_unread explicitly selects unread replies oldest first. include_read false selects unread replies in the \
                chosen order. Only mark_read true marks returned entries read. Optional id selects one helper; since and topic narrow results. Page \
                with offset (default 0, follow next_offset) or cursor (follow next_cursor), never both, keeping the same filters and sort. Headlines \
                end at a word. An id naming a saved agent contact instead reads its conversation through agent.read, with limit and a newest-first \
                sort only; the other filters select helper replies and are refused there, and an ability needs agent.read declared for it.
                """),
            ActionDescriptor(ShelfEntryArgs.self, name: "shelf_entry", answers: BotReply.self,
                run: { context, args in
                    try await context.client.impl_standingBots(context, .shelfEntry(args))
                }, toolClass: .read, capabilities: [.appDataWrite, .externalSend, .notification, .toolCall],
                description: """
                Open a helper's latest settled reply by bot_id, including its full answer, artifacts and actual run status. Or pass id for one \
                exact saved reply; optional bot_id verifies its owner. Marks only the returned entry read by default; mark_read false leaves unread \
                state unchanged. save_to a folder also saves the reply's attached files there.
                """)
        ]
    }
}
