import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopExecutionGate.swift` | Single-flight admission and settlement for loop execution |

internal actor LoopExecutionGate {
    struct Snapshot: Sendable {
        let executing: Bool
        let executionStartedAt: Date?
    }

    private var active = false
    private var accepting = true
    private var worker: Task<LoopTickOutcome, Never>?
    private var activeSince: Date?
    private var idle = ScopedWaiter()
    /// `finish` only releases the execution that owns this token.
    private var generation: UInt64 = 0

    func acquireOrJoin(startedAt: Date) async -> UInt64? {
        guard accepting, !Task.isCancelled else { return nil }
        guard active else {
            active = true
            idle = ScopedWaiter()
            activeSince = startedAt
            generation &+= 1
            return generation
        }
        await idle.park()
        return nil
    }

    func finish(token: UInt64) {
        guard active, token == generation else { return }
        active = false
        activeSince = nil
        idle.resume()
    }

    func retain(_ task: Task<LoopTickOutcome, Never>, token: UInt64) async {
        guard active, token == generation else {
            task.cancel()
            _ = await task.value
            return
        }
        worker = task
        if !accepting { task.cancel() }
    }

    func close() {
        accepting = false
        worker?.cancel()
    }

    func join() async {
        _ = await worker?.value
        if active { await idle.park() }
        _ = await worker?.value
    }
    func reopen() { if !active { accepting = true } }

    func snapshot() -> Snapshot {
        Snapshot(
            executing: active,
            executionStartedAt: activeSince
        )
    }
}
