import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeskActions.swift` | Register delegation status actions |

enum DeskActions {}

extension DeskActions {
    static let collaborationActions: [ActionDescriptor] = [
        ActionDescriptor(DelegationStatusArgs.self, name: "delegation_status", answers: Either<WorkGiven, Either<WorkGiven.Now, JobEntry>>.self,
            run: { context, input in
                try await context.client.impl_delegation_status(context: context, input: input)
            }, toolClass: .read,
            description: """
                My jobs and deliveries, newest first. Give a job ID in detail to open it, or now for sessions, helpers and replies \
                since last look. Discarded text is not recoverable.
                """
        ),
    ]
}
