import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentCommsActions.swift` | Register contact and agent communication actions |

enum AgentCommsActions {}

extension AgentCommsActions {
    static let agentCommunicationActions: [ActionDescriptor] = {
        [
            ActionDescriptor(AgentContactsArgs.self, name: "agent_contacts",
                run: { context, args in
                    try await context.client.impl_agent_contacts(context: context, args: args)
                }, toolClass: .read, description: """
                One short row per contact: name, state and last answered from its thread. details:true includes doors and connection evidence. Set \
                discover true only when the user asks about agents or asks to find agents; ordinary calls reuse observations without discovery.
                """),
            ActionDescriptor(AgentConnectArgs.self, name: "agent_connect",
                preflight: { $0.client.agentHostSetupRefusal(tool: $0.tool, input: $1.wire) },
                approvalReason: { root, canonical, input in
                    ToolDispatcher.hostApprovalReason(input: input, dataRoot: root, usesCanonicalBody: canonical)
                },
                run: { context, args in
                    let result = try await context.client.impl_agent_connect(context: context, args: args)
                    await AgentDiscoverySession.shared.settle(dataRoot: context.runtime.dataRoot)
                    return result
                }, toolClass: .write, capabilities: [.appDataWrite, .credentialWrite, .otherAppSettingsWrite,
                .toolCall], effectInputPolicy: .agentConnection, description: """
                Connect a participant by name, URL or desktop app. First resolve it with agent.contacts; Codex/Claude may also name providers. Call \
                directly: Trust supplies any required approval card with the exact change. Name alone finds a supported installed host and adds one \
                MCP entry for nativeagent-link with a connection-specific key. Connecting Claude Code also turns on \
                cross-session messaging for all Claude Code sessions on this Mac. Disconnect restores that setting if the agent changed it and \
                it still has the value the agent wrote. Setup preserves other settings and keeps the newest NativeAgent backup for \
                each owned section beside its file and removes those backups on disconnect. Unknown/uninstalled hosts leave settings unchanged; no \
                app is restarted unless reopen:true. Setup may run one fixed CLI verification probe asking the participant to answer through the entry; \
                this is a message, not task work or an authority grant. Connected requires an authenticated inbound request, not a successful CLI \
                exit. Otherwise stays configured with the cause; without a probe route, the result names any restart needed and waits for first \
                inbound proof without reading the window. Disconnect: disconnect:true, name:peer:<exact id from agent.contacts>; removes that entry \
                and revokes its key. With endpoint, omitted/auto transport discovers supported A2A/NativeAgent cards through bounded same-origin \
                GETs; explicit a2a/nativeAgent saves without probing. Desktop: transport:desktop, app_bundle_id, optional conversation_label; \
                send-only, using existing Mac permissions to type into its chat. Replies require that app’s nativeagent-link mcp entry and its \
                agent_message tool. Reuses exact discovered/desktop routes.
                """),
            ActionDescriptor(AgentMessageArgs.self, name: "agent_message",
                run: { context, args in
                    try await context.client.impl_agent_message(context: context, args: args)
                }, toolClass: .send, capabilities: [.appDataWrite, .externalSend, .networkRead, .networkWrite,
                .processSpawn, .shell, .toolCall], effectInputPolicy: .agentMessage, description: """
                Send a message to an agent and wait up to wait_seconds (max 120) for a live lane's answer inline; 0 sends and continues. \
                Omitted, it is 20, or 2 when the contact's last three counted sends got no answer within 20 seconds; expects_reply:false \
                holds at most 2 for its receipt. An answered receipt has reply, replied_at and delivery:answered. Timeout preserves queued delivery and the later reply; \
                async lanes return immediately with wait_ignored:lane_is_async. A known agent not yet connected is connected first through its \
                setup gates. Continues the thread. Only where supported, conversation names one and new_conversation:true starts fresh. While its reply \
                is still coming, a new message queues behind it and goes by itself when that reply settles. Queued or delivered is not done; never \
                auto-resend.
                """),
            ActionDescriptor(AgentReadArgs.self, name: "agent_read",
                run: { context, args in
                    try await context.client.impl_agent_read(context: context, args: args)
                }, toolClass: .read, capabilities: [.networkRead, .toolCall], description: """
                Open a participant’s conversation. Omit protocol IDs: the app uses this conversation’s retained thread and exact reply locator. \
                conversation selects a named conversation. Default: who replied, their words and state; details:true adds receipts. Reading sends \
                nothing and never proves completion. Supported routes collect pending replies without polling. Send-only routes cannot read app \
                windows; standalone routes may lack history. Missing/uncertain evidence stays explicit. wait_seconds returns when the in-flight \
                reply settles; await_jobs returns when one of your named lines ends, with its answer and evidence; exact recovery IDs and adapter listing/history filters are below.
                """),
            ActionDescriptor(AgentCancelArgs.self, name: "agent_cancel",
                run: { context, args in
                    try await context.client.impl_agent_cancel(context: context, args: args)
                }, toolClass: .write, capabilities: [.networkWrite, .toolCall], description: """
                Stop the reply an agent is working on in the conversation with it, on that agent's own terms: an A2A task cancel or an ACP \
                session cancel. Some routes have no stop (a desktop app window, Grok Bot); the answer says so and any reply \
                still arrives. The conversation records the stop as stopping, stopped, released (the route has no stop but hands the answer back \
                by itself, so the conversation stops waiting on it) or cannot_stop. Messages you send while a reply is in flight queue behind it \
                and go by themselves when it settles; a stop lets them go now, and clear_queue true \
                withdraws them instead. Stopping never resends anything.
                """)
        ]
    }()
}
