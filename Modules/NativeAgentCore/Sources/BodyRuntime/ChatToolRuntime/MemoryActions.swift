import NativeAgentCore
import SenseCore
// Blueprint: | `MemoryActions.swift` | Register inner-state actions |

enum MemoryActions {}

extension MemoryActions {
    static let innerStateActions: [ActionDescriptor] = {
        [
            ActionDescriptor(InnerStateArgs.self, name: "inner_state",
                run: { context, input in
                    await context.client.impl_inner_state(input: input, surface: context.surface, turn: context.turn)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
        Read the recorded inner state before describing how you feel. Returns \
        fingerprint/subject; mood integral and disposition in words/numbers; \
        recent felt moments (time, subject, valence/arousal/warmth); body words \
        and reported fatigue/time-of-day; dream residue (mood/date), and cares \
        with their stances and open questions. No conversation text \
        or quotes. Read-only; empty sections mean absent state, not read failure.
        """
            ),
        ]
    }()
}
