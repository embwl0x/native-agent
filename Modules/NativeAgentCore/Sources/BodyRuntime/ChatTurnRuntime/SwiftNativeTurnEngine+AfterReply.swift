import Foundation
import Synchronization
// Blueprint: | `SwiftNativeTurnEngine+AfterReply.swift` | Retain private work until the reply releases or abandons it |

extension SwiftNativeTurnEngine {
    /// Saved output releases private work under the originating turn's scopes.
    func afterReply(_ work: @escaping () async -> Void) -> AfterReply {
        let held = AfterReply()
        let id = UUID()
        afterReplyFlights[id] = Task { [flight = held.flight] in
            defer { afterReplyFlights[id] = nil }
            await flight.settled.park()
            if flight.started.load(ordering: .acquiring) { await work() }
            // Dispatch closes after private work, including abandonment when the reply cannot be saved.
            if let finish = flight.completion.withLock({ $0 }) { await finish.run() }
        }
        return held
    }
}
