import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `JobDoorRun.swift` | In-flight job work, cancellation and outstanding permission asks. |

final class JobDoorRun: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)
    private let asks = Mutex((live: [JSONValue: UUID](), tasks: [UUID: Task<Void, Never>]()))

    func startAsk(_ id: JSONValue, _ body: @escaping @Sendable () async -> Void) throws {
        try asks.withLock { active in
            guard active.live[id] == nil else { throw JobDoorFailure("The program repeated a pending request ID.") }
            let token = UUID()
            active.live[id] = token
            active.tasks[token] = Task {
                await body()
                asks.withLock {
                    $0.tasks.removeValue(forKey: token)
                    if $0.live[id] == token { $0.live.removeValue(forKey: id) }
                }
            }
        }
    }

    func withdrawAsk(_ id: JSONValue) {
        let task = asks.withLock { active in active.live.removeValue(forKey: id).flatMap { active.tasks[$0] } }
        task?.cancel()
    }

    func cancelAndJoinAsks() async {
        let active = asks.withLock { Array($0.tasks.values) }
        for task in active { task.cancel() }
        for task in active { await task.value }
    }

    func drive(_ body: @escaping @Sendable () async -> Void) {
        task.withLock { $0 = Task.detached(priority: .utility) { await body() } }
    }

    func cancel() { task.withLock { $0 }?.cancel() }

    func stop() async {
        let running = task.withLock { $0 }
        running?.cancel()
        await running?.value
    }
}
