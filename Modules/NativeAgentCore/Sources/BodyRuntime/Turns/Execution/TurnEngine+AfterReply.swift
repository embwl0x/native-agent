import Foundation
import Synchronization
// Blueprint: | `TurnEngine+AfterReply.swift` | Retain private work until the reply releases or abandons it |

extension TurnEngine {
    func afterReply(_ work: @escaping () async -> Void) -> AfterReply {
        let held = AfterReply()
        let id = UUID()
        afterReplyFlights[id] = Task { [flight = held.flight] in
            defer { afterReplyFlights[id] = nil }
            await flight.settled.park()
            if flight.started.load(ordering: .acquiring) { await work() }
            if let finish = flight.completion.withLock({ $0 }) { await finish.run() }
        }
        return held
    }
}
