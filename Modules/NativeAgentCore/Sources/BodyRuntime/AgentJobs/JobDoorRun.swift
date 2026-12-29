import Synchronization
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `JobDoorRun.swift` | One run at a job door: its asks, the moment its words leave, and a halt that asks the other side to stop, waits for its answer and closes the connection only after |

final class JobDoorRun: Sendable {
    private struct Held {
        var halts = 0
        var sent = false
        var interrupt: (@Sendable () async -> Void)?
        var failure: String?
    }

    private let held = Mutex(Held())
    private let cut: @Sendable () async -> Void
    private let driver = Mutex<Task<Void, Never>?>(nil)
    private let over = ScopedWaiter()
    private let asks = Mutex((live: [JSONValue: UUID](), tasks: [UUID: Task<Void, Never>]()))

    init(cut: @escaping @Sendable () async -> Void) { self.cut = cut }

    var halted: Bool { held.withLock { $0.halts > 0 } }
    var sent: Bool { held.withLock { $0.sent } }
    var failure: String? { held.withLock { $0.failure } }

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
        driver.withLock { task in
            task = Task.detached(priority: .utility) { [self] in
                await body()
                driver.withLock { $0 = nil }
                over.resume()
            }
        }
    }

    func leaving(_ claim: () throws -> Void) throws {
        try held.withLock {
            guard $0.halts == 0 else { throw JobHalted() }
            try claim()
            $0.sent = true
        }
    }

    func begun(_ interrupt: @escaping @Sendable () async -> Void) {
        let now = held.withLock {
            $0.sent = true
            $0.interrupt = interrupt
            return $0.halts > 0
        }
        if now { Task.detached { await interrupt() } }
    }

    func halt() {
        let (wait, interrupt) = held.withLock { held in
            defer { held.halts += 1 }
            return (held.halts == 0 && held.sent, held.interrupt)
        }
        if wait, let interrupt { Task.detached { await interrupt() } }
        Task.detached { [self] in
            if wait {
                await over.park(budget: OperationWaitBudget().capped(seconds: 10))
            }
            let current = driver.withLock { $0 }
            current?.cancel()
            await cut()
        }
    }

    func fail(_ failure: JobDoorFailure) {
        held.withLock { if $0.failure == nil { $0.failure = failure.message } }
        Task.detached { [cut] in await cut() }
    }
}
