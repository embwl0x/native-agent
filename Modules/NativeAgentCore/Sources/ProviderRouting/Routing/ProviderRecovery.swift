import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ProviderRecovery.swift` | One stem's provider reconnect allowance, carried on its calls, and server-directed waits |

public final class ProviderRecovery: Sendable {
    public struct Stopped: Error, Sendable, LocalizedError, ProviderFailureWrapping {
        public let providerFailureCause: any Error
        let reconnectUsed: Bool
        public var errorDescription: String? {
            let reason = reconnectUsed ? "The provider request failed again; this turn stopped."
                : "The provider request cannot reconnect; this turn stopped."
            let until = (providerFailureCause as? ProviderFailure.Diagnostic)?.retryAfter.flatMap { $0 > 0 ? $0 : nil }.map {
                " The provider says it serves again around "
                    + Date().addingTimeInterval(TimeInterval($0)).formatted(date: .abbreviated, time: .shortened) + "."
            } ?? ""
            return reason + " " + ProviderFailure.diagnosticDescription(providerFailureCause) + until
        }
    }

    private struct Pending: Sendable {
        let cause: any Error
        let reconnect: ProviderRecoveryPolicy.Reconnect
        var unreached: Int?
    }
    private struct State {
        var reconnectUsed = false
        var unreached = 0
        var pending: Pending?
        var waiting: Task<Result<Void, Error>, Never>?
        var stopped: Stopped?
    }
    private let state = Mutex(State())
    public init() {}

    public var stopped: Stopped? { state.withLock { $0.stopped } }

    func completed() {
        state.withLock {
            guard $0.pending == nil, $0.waiting == nil, $0.stopped == nil else { return }
            $0.reconnectUsed = false
            $0.unreached = 0
        }
    }

    func failed(_ error: Error, admitted: Bool, retryAfter: Int?) -> Error {
        let unreached = !admitted && ProviderFailure.unreached(error)
        if !unreached { state.withLock { $0.unreached = 0 } }
        let normalized = ProviderFailure.normalize(error, admitted: admitted)
        if normalized is CancellationError || ProviderFailure.classify(normalized) == .outputLimit { return normalized }
        return state.withLock { state -> Error in
            if let stopped = state.stopped { return stopped }
            let failure: Error
            if let diagnostic = normalized as? ProviderFailure.Diagnostic {
                failure = ProviderFailure.Diagnostic(cause: diagnostic.cause, detail: diagnostic.detail,
                    deadlineExpired: diagnostic.deadlineExpired, admitted: diagnostic.admitted, repair: diagnostic.repair,
                    tries: state.reconnectUsed ? 2 : 1, retryAfter: diagnostic.retryAfter ?? retryAfter,
                    unreached: diagnostic.unreached)
            } else { failure = normalized }
            let reconnect = ProviderRecoveryPolicy.reconnect(failure)
            if reconnect == nil, !ProviderRecoveryPolicy.isRecoverable(failure) { return failure }
            if unreached, reconnect == .network {
                state.unreached += 1
                state.pending = Pending(cause: failure, reconnect: .network, unreached: state.unreached)
                return failure
            }
            guard !state.reconnectUsed, let reconnect else {
                let stopped = Stopped(providerFailureCause: failure, reconnectUsed: state.reconnectUsed)
                state.stopped = stopped
                return stopped
            }
            state.pending = Pending(cause: failure, reconnect: reconnect)
            return failure
        }
    }

    func unsent(_ failure: Error) -> Bool {
        state.withLock { $0.pending?.unreached != nil } && !(failure is Stopped)
    }

    func beforeRequest(_ call: LLMCall) async throws {
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
        let gate = state.withLock { state -> Result<Task<Result<Void, Error>, Never>?, Error> in
            if let stopped = state.stopped { return .failure(stopped) }
            if let waiting = state.waiting { return .success(waiting) }
            guard let pending = state.pending else { return .success(nil) }
            state.pending = nil
            if pending.unreached == nil { state.reconnectUsed = true }
            let waiting = Task { await Self.wait(pending, call: call) }
            state.waiting = waiting
            return .success(waiting)
        }
        let waiting = try gate.get()
        if let waiting {
            call.replyWork?.own(waiting)
            let result = await withTaskCancellationHandler { await waiting.value } onCancel: { waiting.cancel() }
            state.withLock { $0.waiting = nil }
            try result.get()
        }
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
        if let stopped { throw stopped }
    }

    private static func wait(_ pending: Pending, call: LLMCall) async -> Result<Void, Error> {
        do {
            try Task.checkCancellation()
            let label = call.admission.map { ProviderRouter.displayName(for: $0.provider) } ?? "Provider"
            let detail: String
            switch pending.reconnect {
            case .network where pending.unreached != nil: detail = "\(label) could not be reached; nothing was sent, sending when it can be reached"
            case .network: detail = "\(label) dropped the connection; reconnecting when this Mac's network is available"
            case .provider: detail = "\(label) was overloaded; reconnecting once"
            }
            await ProviderWire.status(kind: "provider.reconnecting", detail: detail,
                facts: ["cause": .string(ProviderFailure.diagnosticDescription(pending.cause)),
                        "attempt": .int(Int64((pending.unreached ?? 1) + 1))], call: call)
            switch pending.reconnect {
            case .network:
                await ProviderWire.waiting(on: "network path", detail: detail, call: call)
                if let unreached = pending.unreached {
                    try await Task.sleep(for: .seconds(min(60, 1 << min(unreached - 1, 6))))
                } else {
                    try await NetworkSense.returns()
                }
            case .provider: break
            }
            try Task.checkCancellation()
            if call.replyWork?.isStopped == true { throw CancellationError() }
            return .success(())
        } catch { return .failure(error) }
    }
}

private enum ProviderRecoveryPart: LLMCallPart { static let unset: ProviderRecovery? = nil }

extension LLMCall {
    public var providerRecovery: ProviderRecovery? {
        get { self[ProviderRecoveryPart.self] }
        set { self[ProviderRecoveryPart.self] = newValue }
    }
}
