import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeskActions.swift` | Register delegation status actions |

enum DeskActions {}

extension DeskActions {
    static let collaborationActions: [ActionDescriptor] = [
        ActionDescriptor(DelegationStatusArgs.self, name: "delegation_status", answers: Either<WorkGiven, WorkGiven.Now>.self,
            run: { context, input in
                try await context.client.impl_delegation_status(context: context, input: input)
            }, toolClass: .read,
            description: """
                What other agents are doing: detail now for sessions, helpers and replies since last look. Otherwise my jobs and retained \
                deliveries newest first. Open one with agent.read {job}. Discarded text is not recoverable.
                """
        ),
    ]
}
