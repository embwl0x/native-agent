import BodyRuntime
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptFinding.swift` | `TranscriptFinding`: what the find in one conversation holds while words are being looked for: its finder, what its document was read from (`Sight`: the conversation as it stands, its live views' drawings and places and the Inbox's revision) and the read under way, shared by every reader looking in it and ended with the last one's words or when nobody shows the conversation |

@MainActor
final class TranscriptFinding {
    struct Sight: Equatable {
        let standing: ConversationStanding
        let views: [ConversationPanes.Revision]
        let inbox: String?
    }

    let finder = TranscriptFinder()
    var read: Sight?
    var readers: Set<UUID> = []
    var reading: (sight: Sight, task: Task<Void, any Error>)?

    func end() {
        reading?.task.cancel()
        reading = nil
        Task { [finder] in await finder.close() }
    }
}
