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
        ifRegistered stillRegistered: @Sendable () async -> Bool, execution: ManagedLoopExecution
    ) async -> LoopTickOutcome {
        guard let token = await gate.acquireOrJoin(startedAt: Date()) else {
            return .skipped(reason: LoopTickOutcome.coalescedSkipReason)
        }
        if !(await stillRegistered()) {
            await gate.finish(token: token)
            await onFinished()
            return .skipped(
                reason: LoopTickOutcome.notDueSkipReason,
                healthNeutral: true
            )
        }
        let loop = underlying
        let agentExists = agentExists
        let child = Task {
            // The one gate for the agent's passes: before setup finishes there is no agent, so its pass is not started and records no failure.
            let outcome: LoopTickOutcome
            if loop.needsAgent && !agentExists() {
                outcome = .notNeeded(LoopTickOutcome.waitingForSetup)
            } else {
                outcome = await loop.tickOutcome()
            }
            // Only an uncancelled body that ran may stamp its own writes.
            if !Task.isCancelled && !outcome.isHealthNeutralSkip {
                PhysiologySelfWriteRegistry.shared.stampAfterTick(loopId: loopId)
            }
            await finishAfterRecording(token: token, accounting: execution.accounting)
            return outcome
        }
        await gate.retain(child, token: token)
        return await withTaskCancellationHandler {
            await child.value
        } onCancel: {
            child.cancel()
        }
    }

    private func finishAfterRecording(
        token: UInt64, accounting: LoopTickAccounting
    ) async {
        let release: @Sendable () async -> Void = {
            await gate.finish(token: token)
            await onFinished()
        }
        await accounting.releaseAfterRecording(release)
    }
}
