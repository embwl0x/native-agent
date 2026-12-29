import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `MacControlInFlightExecution.swift` | One stored Mac execution's response signal, cancellation and actual exit |

final class MacControlInFlightExecution: Sendable {
    struct Settlement: Sendable {
        let response: MacControlResult
        let failure: Error?

        var confirmation: Result<Void, Error> {
            if let failure { return .failure(failure) }
            return .success(())
        }
    }

    private struct State: Sendable {
        var settlement: Settlement?
        var stopCause: MacControlOperationStopCause?
        var waiters: [UUID: ContinuationOnce<Result<Void, Error>>] = [:]
    }

    private let task: Task<MacControlResult, Error>
    private let signal = ContinuationOnce<Void>()
    private let state = Mutex(State())
    var settledResult: MacControlResult? { state.withLock { $0.settlement?.response } }
    var stopCause: MacControlOperationStopCause? { state.withLock { $0.stopCause } }

    init(task: Task<MacControlResult, Error>) {
        self.task = task
    }

    func wait(context: MacOperationContext) async {
        await signal.wait(budget: context.waitBudget, cancellingWith: (), onCancel: {
            self.stop(context.expired ? .deadline : .cancelled)
        })
    }
    func finish(_ settlement: Settlement) {
        let waiters = state.withLock {
            $0.settlement = settlement
            let waiters = Array($0.waiters.values)
            $0.waiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume(settlement.confirmation) }
        signal.resume(())
    }

    func waitForSettlement() async throws {
        let id = UUID()
        let waiter = ContinuationOnce<Result<Void, Error>>()
        let completed = state.withLock { state -> Settlement? in
            if let settlement = state.settlement { return settlement }
            state.waiters[id] = waiter
            return nil
        }
        if let completed { waiter.resume(completed.confirmation) }
        defer { _ = state.withLock { $0.waiters.removeValue(forKey: id) } }
        try await waiter.wait(cancellingWith: .failure(CancellationError())).get()
    }

    func requestCancellation(_ cause: MacControlOperationStopCause = .cancelled) {
        signal.resume(()) { self.stop(cause) }
    }

    private func stop(_ cause: MacControlOperationStopCause) {
        state.withLock { $0.stopCause = cause }
        task.cancel()
    }

}
