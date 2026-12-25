import Foundation
import Synchronization
// Blueprint: | `OpenedConnections.swift` | `OpenedConnections`: which provider addresses have a connection opened ahead of a request, each opened once at a time and remembered only when it answered |

enum OpenedConnections {
    private enum State { case opening, open(ContinuousClock.Instant) }

    private static let keeps = Duration.seconds(60)
    private static let states = Mutex<[URL: State]>([:])

    static func open(_ address: URL, by attempt: () async -> Bool) async {
        let isOurs = states.withLock { states in
            switch states[address] {
            case .opening?: return false
            case .open(let at)? where ContinuousClock.now - at < keeps: return false
            case .open?, nil:
                states[address] = .opening
                return true
            }
        }
        guard isOurs else { return }
        let answered = await attempt()
        states.withLock { $0[address] = answered ? .open(.now) : nil }
    }
}
