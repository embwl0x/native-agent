import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ManagedLoopRunner.swift` | Runs admitted managed-loop ticks and reports their outcome |

internal struct ManagedLoopRunner: LoopRunner {
    let underlying: any LoopRunner
    let gate: LoopExecutionGate
    let onFinished: @Sendable () async -> Void
    let agentExists: @Sendable () -> Bool

    var loopId: String { underlying.loopId }
    var wake: OrganWake { underlying.wake }
    var waitingOn: String { underlying.waitingOn }

    func tickOutcome() async -> LoopTickOutcome {
        .failed(error: "Background work must start through its manager so its result is recorded.")
    }

    func shutdown() async {
        await gate.close()
        await underlying.shutdown()
        await settle { await gate.join() }
    }

    func tickOutcome(
        ifRegistered stillRegistered: @Sendable () async -> Bool,
        record: @escaping @Sendable (LoopTickOutcome, Date, Duration) async -> Void
    ) async -> LoopTickOutcome {
        guard let startedAt = await gate.acquireOrJoin() else {
            return .skipped(reason: LoopTickOutcome.coalescedSkipReason, kind: .coalesced)
        }
        if !(await stillRegistered()) {
            await gate.finish()
            await onFinished()
            return .skipped(reason: LoopTickOutcome.notDueSkipReason, kind: .notDue)
        }
        let loop = underlying
        let agentExists = agentExists
        let start = ContinuousClock.now
        let child = Task {
            let outcome: LoopTickOutcome
            if loop.needsAgent && !agentExists() {
                outcome = .notNeeded(LoopTickOutcome.waitingForSetup)
            } else {
                outcome = await loop.tickOutcome()
            }
            if !Task.isCancelled && !outcome.isHealthNeutralSkip {
                PhysiologySelfWriteRegistry.shared.stampAfterTick(loopId: loopId)
            }
            return outcome
        }
        await gate.retain(child)
        let outcome = await withTaskCancellationHandler {
            await child.value
        } onCancel: {
            child.cancel()
        }
        let elapsed = ContinuousClock.now - start
        await settle {
            await record(outcome, startedAt, elapsed)
            await gate.finish()
            await onFinished()
        }
        return outcome
    }
}
