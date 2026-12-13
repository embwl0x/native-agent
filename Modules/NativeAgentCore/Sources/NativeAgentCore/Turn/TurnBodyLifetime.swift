import Synchronization
// Blueprint: | `TurnBodyLifetime.swift` | Retain an admitted body through shutdown and settlement |

public final class TurnBodyLifetime<T: Sendable>: Sendable {
    private let state = Mutex((task: Optional<Task<T, Error>>.none, closed: false))

    public init() {}

    public func cancel() {
        let running = state.withLock { $0.closed = true; return $0.task }
        running?.cancel()
    }

    public func run(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            let running: Task<T, Error> = try state.withLock { state in
                try Task.checkCancellation()
                guard !state.closed, state.task == nil else { throw CancellationError() }
                let running = Task { try Task.checkCancellation(); return try await work() }
                state.task = running
                return running
            }
            return try await running.value
        } onCancel: {
            self.cancel()
        }
    }

    @discardableResult
    public func finish() async -> Result<T, Error>? {
        let running = state.withLock { $0.closed = true; return $0.task }
        running?.cancel()
        return await settle { await running?.result }
    }
}
