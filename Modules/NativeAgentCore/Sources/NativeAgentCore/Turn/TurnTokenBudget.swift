import Foundation
import Synchronization
// Blueprint: | `TurnTokenBudget.swift` | Per-turn output allowance, attempt charges and next-request admission |

public final class TurnTokenBudget: Sendable {
    public enum Spent: String, LocalizedError, Sendable {
        case limit = "Stopped at the per-run token limit."
        case unmeasured = "Stopped because the provider didn't report how many output tokens the last call used."

        public var errorDescription: String? { rawValue }
    }

    package struct Usage: Sendable {
        package var reported = 0
        package var measured: Int? {
            hasMeasurement && !hasUnknownAttempt ? reported : nil
        }
        fileprivate var hasMeasurement = false
        fileprivate var hasUnknownAttempt = false
    }

    private struct State {
        var usage = Usage()
        var refusal: Spent?
        var inFlight = false
        var waiters: [AsyncStream<Void>.Continuation] = []
    }
    public let allowance: Int
    private let state = Mutex(State())

    public init(tokens: Int) {
        allowance = max(0, tokens)
    }

    package var refusal: Spent? { state.withLock { $0.refusal } }

    package func beginRequest() async throws {
        while true {
            try Task.checkCancellation()
            let pending = try state.withLock { state -> AsyncStream<Void>? in
                if state.inFlight { return Self.waitForSettlement(&state) }
                let refusal: Spent? = if state.usage.reported >= allowance { .limit }
                    else if state.usage.hasUnknownAttempt { .unmeasured }
                    else { nil }
                if let refusal {
                    state.refusal = refusal
                    throw refusal
                }
                state.inFlight = true
                return nil
            }
            guard let pending else { return }
            var iterator = pending.makeAsyncIterator()
            _ = await iterator.next()
        }
    }

    package func finishRequest(reportedOutputTokens: Int?, mayHaveProducedOutput: Bool) {
        let waiters = state.withLock { state in
            if let reportedOutputTokens, reportedOutputTokens >= 0 {
                let total = state.usage.reported.addingReportingOverflow(reportedOutputTokens)
                state.usage.reported = total.overflow ? Int.max : total.partialValue
                state.usage.hasMeasurement = true
                if total.overflow { state.usage.hasUnknownAttempt = true }
            } else if mayHaveProducedOutput {
                state.usage.hasUnknownAttempt = true
            }
            state.inFlight = false
            let waiters = state.waiters
            state.waiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.finish() }
    }

    package func settledUsage() async -> Usage {
        await settle {
            while true {
                let snapshot = self.state.withLock { state -> (Usage, AsyncStream<Void>?) in
                    (state.usage, state.inFlight ? Self.waitForSettlement(&state) : nil)
                }
                guard let pending = snapshot.1 else { return snapshot.0 }
                var iterator = pending.makeAsyncIterator()
                _ = await iterator.next()
            }
        }
    }

    private static func waitForSettlement(_ state: inout State) -> AsyncStream<Void> {
        let signal = AsyncStream<Void>.makeStream()
        state.waiters.append(signal.continuation)
        return signal.stream
    }
}
