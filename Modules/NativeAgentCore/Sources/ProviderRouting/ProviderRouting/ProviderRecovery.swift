import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ProviderRecovery.swift` | Turn-owned provider reconnect allowance and server-directed waits |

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
    }
    private struct State {
        var reconnectUsed = false
        var pending: Pending?
        var waiting: Task<Result<Void, Error>, Never>?
        var stopped: Stopped?
    }
    private let state = Mutex(State())
    private let owner = Mutex<String?>(nil)
    public init() {}

    /// Whether a call on `provider` shares this recovery. A nested thought on another provider recovers on its own.
    func serves(_ provider: String?) -> Bool {
        owner.withLock { owner in
            if owner == nil { owner = provider }
            return owner == provider
        }
    }

    public var stopped: Stopped? { state.withLock { $0.stopped } }

    func completed(reconnecting: Bool) {
        guard reconnecting else { return }
        state.withLock {
            guard $0.reconnectUsed, $0.pending == nil, $0.waiting == nil, $0.stopped == nil else { return }
            $0.reconnectUsed = false
        }
    }

    func failed(_ error: Error, admitted: Bool, retryAfter: Int?) -> Error {
        let normalized = ProviderFailure.normalize(error, admitted: admitted)
        if normalized is CancellationError || ProviderFailure.classify(normalized) == .outputLimit { return normalized }
        return state.withLock { state -> Error in
            if let stopped = state.stopped { return stopped }
            let failure: Error
            if let diagnostic = normalized as? ProviderFailure.Diagnostic {
                failure = ProviderFailure.Diagnostic(cause: diagnostic.cause, detail: diagnostic.detail,
                    deadlineExpired: diagnostic.deadlineExpired, admitted: diagnostic.admitted, repair: diagnostic.repair,
                    tries: state.reconnectUsed ? 2 : 1, retryAfter: diagnostic.retryAfter ?? retryAfter)
            } else { failure = normalized }
            let reconnect = ProviderRecoveryPolicy.reconnect(failure)
            if reconnect == nil, !ProviderRecoveryPolicy.isRecoverable(failure) { return failure }
            guard !state.reconnectUsed, let reconnect else {
                let stopped = Stopped(providerFailureCause: failure, reconnectUsed: state.reconnectUsed)
                state.stopped = stopped
                return stopped
            }
            state.pending = Pending(cause: failure, reconnect: reconnect)
            return failure
        }
    }

    func beforeRequest(_ call: LLMCall) async throws -> Bool {
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
        let gate = state.withLock { state -> Result<Task<Result<Void, Error>, Never>?, Error> in
            if let stopped = state.stopped { return .failure(stopped) }
            if let waiting = state.waiting { return .success(waiting) }
            guard let pending = state.pending else { return .success(nil) }
            state.pending = nil
            state.reconnectUsed = true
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
        return waiting != nil
    }

    private static func wait(_ pending: Pending, call: LLMCall) async -> Result<Void, Error> {
        do {
            try Task.checkCancellation()
            let label = call.admission.map { SwiftNativeProviderRouting.displayName(for: $0.provider) } ?? "Provider"
            let detail: String
            switch pending.reconnect {
            case .network: detail = "\(label) dropped the connection; reconnecting when this Mac's network is available"
            case .provider: detail = "\(label) was overloaded; reconnecting once"
            }
            await ProviderWire.status(kind: "provider.reconnecting", detail: detail,
                facts: ["cause": .string(ProviderFailure.diagnosticDescription(pending.cause)), "attempt": .int(2)], call: call)
            switch pending.reconnect {
            case .network:
                await ProviderWire.waiting(on: "network path", detail: detail, call: call)
                try await NetworkSense.returns()
            case .provider: break
            }
            try Task.checkCancellation()
            if call.replyWork?.isStopped == true { throw CancellationError() }
            return .success(())
        } catch { return .failure(error) }
    }
}
