import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+PrivateChoice.swift` | `PrivateChoice`: what the agent chose to keep in mind for this conversation and not to say; one that cannot be read is said to be unknown, and the next one held writes the file fresh |

extension TurnEngine {
    typealias PrivateChoice = (words: String, nanoseconds: UInt64)

    func privateChoice(in sessionID: String?) async throws -> PrivateChoice {
        let start = DispatchTime.now().uptimeNanoseconds
        guard let root = remPinsDataRoot, let sessionID else { return ("", 0) }
        guard NativeAgentChatSessionID.isSafePathComponent(sessionID) else { throw CocoaError(.fileReadInvalidFileName) }
        do {
            let held = try await ChatSessionScratch.workingMemory(dataRoot: root, sessionID: sessionID)
            return (held.map { "My private working memory for this conversation (not spoken):\n" + $0 } ?? "",
                    DispatchTime.now().uptimeNanoseconds &- start)
        } catch {
            if error is CancellationError { throw error }
            return ("My private working memory in chat/sessions/\(sessionID)/scratch.json does not read: \(error.localizedDescription) "
                        + "My held choice is unknown; this does not establish that I made none. Holding one again writes the file fresh.",
                    DispatchTime.now().uptimeNanoseconds &- start)
        }
    }
}
