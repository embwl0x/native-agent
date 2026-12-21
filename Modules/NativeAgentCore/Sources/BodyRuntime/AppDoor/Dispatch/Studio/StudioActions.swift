import NativeAgentCore
import SenseCore
// Blueprint: | `StudioActions.swift` | Register the Studio dream diary action |

enum StudioActions {}

extension StudioActions {
    static let dreamActions: [ActionDescriptor] = {
        [
            ActionDescriptor(DreamDiaryReadArgs.self, name: "dream_diary_read",
                run: { context, input in
                    try await context.client.impl_dream_diary_read(input: input)
                }, toolClass: .read,
                description: """
        Read the dream diary on demand. No arguments: weekly index with dates, \
        latest dream, all runs in `dreams`, and whether each is rested (`archived`). `date` \
        (YYYY-MM-DD, or a dream's cited name) reads one night, including rested dreams. `query` finds text \
        matches, newest first. Each entry is capped at 20,000 characters with \
        truncation reported. Index/search scan at most 365 entries; weeks/limit \
        bound returned rows. Read-only; a read failure answers status error, never an \
        empty diary. No automatic reads.
        """
            ),
        ]
    }()
}
