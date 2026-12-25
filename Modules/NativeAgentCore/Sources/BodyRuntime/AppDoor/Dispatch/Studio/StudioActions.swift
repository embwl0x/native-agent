import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `StudioActions.swift` | Register the Studio dream diary action |

enum StudioActions {}

extension StudioActions {
    static let dreamActions: [ActionDescriptor] = {
        [
            ActionDescriptor(DreamDiaryReadArgs.self, name: "dream_diary_read", answers: DreamDiaryAnswer.self,
                run: { context, input in
                    try await context.client.impl_dream_diary_read(input: input, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
        Read my dream diary. With no arguments I see the weekly index with dates, latest dream, all runs in dreams and rested status (archived). \
        date or a cited dream name opens a night, including rested dreams. query finds matching nights. Index and search scan up to 365 entries.
        """
            ),
        ]
    }()
}
