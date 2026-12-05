import Foundation
import Synchronization
// Blueprint: | `MacControlInFlightRegistry.swift` | Keyed ownership of in-flight stored Mac executions |

final class MacControlInFlightRegistry: Sendable {
    static let shared = MacControlInFlightRegistry()
    private struct State {
        var executions: [Key: MacControlInFlightExecution] = [:]
        var completed: [Key] = []
    }
    private let state = Mutex(State())
    struct Key: Hashable, Sendable {
        let store: URL
        let operationId: String
    }

    func insert(_ execution: MacControlInFlightExecution, key: Key) {
        state.withLock { $0.executions[key] = execution }
    }

    func finished(key: Key) {
        state.withLock { state in
            state.completed.append(key)
            while state.completed.count > 32 {
                let oldest = state.completed.removeFirst()
                state.executions.removeValue(forKey: oldest)
            }
        }
    }

    func execution(key: Key) -> MacControlInFlightExecution? {
        state.withLock { $0.executions[key] }
    }
}
