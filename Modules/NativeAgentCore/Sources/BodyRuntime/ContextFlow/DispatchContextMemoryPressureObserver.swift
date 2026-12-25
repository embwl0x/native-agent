import Synchronization
import MindCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `DispatchContextMemoryPressureObserver.swift` | `DispatchContextMemoryPressureObserver`: cancellable shared memory-pressure subscription; ContextFlow retains policy |


final class DispatchContextMemoryPressureObserver: Sendable {
    private let observation = Mutex<Task<Void, Never>?>(nil)

    func start(
        handler: @escaping @Sendable (ContextArenaPressure) async -> Void
    ) {
        observation.withLock { task in
            guard task == nil else { return }
            let changes = MemoryPressureSense.changes
            task = Task { [weak self] in
                for await level in changes {
                    guard !Task.isCancelled, self != nil else { return }
                    let pressure = NativeContextFlowRuntime.memoryPressureLevel(hasCritical: level == .critical, hasWarning: level == .warning)
                    await handler(pressure)
                }
            }
        }
    }

    func stop() async {
        let task = observation.withLock { task in
            defer { task = nil }
            return task
        }
        task?.cancel()
        await task?.value
    }
}
