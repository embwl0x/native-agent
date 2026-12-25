import NativeAgentCore
import SenseCore
// Blueprint: | `MemoryActions.swift` | Register inner-state actions |

enum MemoryActions {}

extension MemoryActions {
    static let innerStateActions: [ActionDescriptor] = {
        [
            ActionDescriptor(InnerStateArgs.self, name: "inner_state", answers: InnerStateAnswer.self,
                run: { context, input in
                    try await context.client.impl_inner_state(input: input, surface: context.surface, turn: context.turn)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
        Read current feeling, mood, disposition, and body evidence before describing how you feel. \
        Verified user turns can also read subjects, felt moments, dream residue, and history. \
        Verified peer turns get compact detail and their permitted cares. The result reports \
        when cognition is off, unavailable, or failed to start.
        """
            ),
        ]
    }()
}
