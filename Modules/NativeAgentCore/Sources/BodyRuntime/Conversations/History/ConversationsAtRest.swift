import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ConversationsAtRest.swift` | `ConversationsAtRest`: what the conversations hold in memory between uses, given back together when the Mac asks for memory: the saved rows, their ends, the laid histories and the open rows of every conversation no turn is running in, and the index of every saved message, which the history database opens again. With the cached result pages and parsed tables given back too, while the Mac is short nothing is laid ahead of a turn |

enum ConversationsAtRest {
    static var mayWarm: Bool { !MemoryPressureSense.isShort }

    static func follow(dataRoot: URL) async {
        for await level in MemoryPressureSense.changes where level != .normal {
            let working = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
            let given = StandingTranscripts.rest(sparing: working) + LaidHistories.rest(sparing: working) + DecodedRows.rest()
                + ChatHistoryIndex.rest()
            await ProviderToolResultRecoveryStore.shared.rest()
            ChatMarkdownTableParser.rest()
            nativeLog("Memory pressure %@: conversations at rest gave back %ld MB, %ld in hand kept", "\(level)", given / 1_048_576, working.count)
        }
    }
}
