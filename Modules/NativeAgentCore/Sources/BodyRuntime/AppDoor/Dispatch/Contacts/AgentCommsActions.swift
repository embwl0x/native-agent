import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentCommsActions.swift` | Register contact and agent communication actions |

enum AgentCommsActions {}

extension AgentCommsActions {
    static let agentCommunicationActions: [ActionDescriptor] = {
        [
            ActionDescriptor(AgentContactsArgs.self, name: "agent_contacts", answers: AgentContactList.self,
                run: { context, args in
                    try await context.client.impl_agent_contacts(context: context, args: args)
                }, toolClass: .read, description: """
                List contacts, state and last answer. details:true adds reach and Trust. Add discover with a saved agent ID for connection evidence. \
                Use discover:true only when the user asks about agents or asks to find agents.
                """),
            ActionDescriptor(AgentConnectArgs.self, name: "agent_connect", answers: AgentConnected.self,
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
                Connect an agent; by name, URL or desktop app. First resolve it with agent.contacts; Codex/Claude may also name providers. Call \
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
            ActionDescriptor(AgentMessageArgs.self, name: "agent_message", answers: AgentSent.self,
                run: { context, args in
                    try await context.client.impl_agent_message(context: context, args: args)
                }, toolClass: .send, capabilities: [.appDataWrite, .externalSend, .networkRead, .networkWrite,
                .processSpawn, .shell, .toolCall], effectInputPolicy: .agentMessage, description: """
                Send a message to an agent; wait up to wait_seconds (max 120) for a live lane's answer inline; 0 sends and continues. \
                Omitted, it is 20, or 2 when the contact's last three counted sends got no answer within 20 seconds; expects_reply:false \
                holds at most 2 for its receipt. An answered receipt has reply, replied_at and delivery:answered. Timeout preserves queued delivery and the later reply; \
                async lanes return immediately with wait_ignored:lane_is_async. A known agent not yet connected is connected first through its \
                setup gates. Continues the thread. Only where supported, conversation names one and new_conversation:true starts fresh. While its reply \
                is still coming, a new message queues behind it and goes by itself when that reply settles. Queued or delivered is not done; never \
                auto-resend.
                """),
            ActionDescriptor(AgentReadArgs.self, name: "agent_read", answers: Either<AgentThread, Either<JobEntry, JobsAwaited>>.self,
                run: { context, args in
                    try await context.client.impl_agent_read(context: context, args: args)
                }, toolClass: .read, capabilities: [.networkRead, .toolCall], description: """
                Read a contact’s exchanges, newest first. Use conversation for one thread, exchange alone for one uniquely saved send, \
                details:true for the latest receipt. Omit protocol IDs. wait_seconds waits for an in-flight reply. Use job with wait_seconds \
                or await_jobs for work given out here. A read sends nothing and never proves completion.
                """),
            ActionDescriptor(AgentCancelArgs.self, name: "agent_cancel", answers: Either<AgentStopped, JobEntry>.self,
                run: { context, args in
                    try await context.client.impl_agent_cancel(context: context, args: args)
                }, toolClass: .write, capabilities: [.networkWrite, .toolCall], description: """
                \(DoorActionArguments.choices(AgentCancelArgs.ways))
                A job stops work or only its watch on a live send. A waiting card is taken back unsent. \
                ACP and A2A may stop remotely. Released ends my wait only. Replies may still arrive. I never resend.
                """)
        ]
    }()
}
