import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopExecutionGate.swift` | Single-flight admission and settlement for loop execution |

internal actor LoopExecutionGate {
    private var accepting = true
    private var worker: Task<LoopTickOutcome, Never>?
    private(set) var activeSince: Date?
    private var idle = ScopedWaiter()

    func acquireOrJoin() async -> Date? {
        guard accepting, !Task.isCancelled else { return nil }
        if activeSince != nil {
            await idle.park()
            return nil
        }
        idle = ScopedWaiter()
        activeSince = Date()
        return activeSince
    }

    func finish() {
        worker = nil
        activeSince = nil
        idle.resume()
    }

    func retain(_ task: Task<LoopTickOutcome, Never>) {
        worker = task
        if !accepting { task.cancel() }
    }

    func close() {
        accepting = false
        worker?.cancel()
    }

    func join() async {
        if activeSince != nil { await idle.park() }
    }

    func reopen() { if activeSince == nil { accepting = true } }
}
