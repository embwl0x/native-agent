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
        latest dream, all runs in `dreams`, and archive status. `date` \
        (YYYY-MM-DD) reads one night, including archives. `query` finds text \
        matches, newest first. Each entry is capped at 20,000 characters with \
        truncation reported. Index/search scan at most 365 entries; weeks/limit \
        bound returned rows. Read-only; storage/partial fields distinguish \
        unreadable entries from an empty result. No automatic reads.
        """
            ),
        ]
    }()
}
