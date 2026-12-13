import NativeAgentCore
// Blueprint: | `DeskActions.swift` | Register delegation status actions |

enum DeskActions {}

extension DeskActions {
    static let collaborationActions: [ActionDescriptor] = [
        ActionDescriptor(DelegationStatusArgs.self, name: "delegation_status",
            run: { context, input in
                try await context.client.impl_delegation_status(invocation: context.invocation, input: input)
            }, toolClass: .read,
            description: """
                My jobs (work I gave other agents and my own lines with agent.job, newest first) and retained reply deliveries \
                (answers owed to, delivered to or let go for the chats and contacts that asked). agent.read {job} opens one job; agent.read \
                opens a conversation. Discarded text is not recoverable.
                """
        ),
    ]
}
