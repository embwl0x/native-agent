import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ProviderRecovery.swift` | A request the provider did not answer is asked again, paced, until it is answered or its caller stops it; one an account said no to is asked again behind its hold |

public final class ProviderRecovery: Sendable {
    private struct Unanswered: Sendable {
        let cause: any Error
        let ask: Int
        let seconds: Int
    }
    private struct State {
        var asks = 0
        var disconnected: Date?
        var pending: Unanswered?
        var waiting: Task<Result<Void, Error>, Never>?
        var held = false
    }
    private let state = Mutex(State())
    let once: Bool
    public init(once: Bool = false) { self.once = once }

    public var asksAgain: Bool { state.withLock { $0.pending != nil || $0.held } }

    static func spacing(_ asks: Int) -> Int { min(60, 1 << min(asks, 6)) }

    func held(_ held: Bool) { state.withLock { $0.held = held } }

    func refused(by spent: TurnTokenBudget.Spent) -> Error {
        state.withLock { state in
            defer { state.pending = nil }
            return state.pending?.cause ?? spent
        }
    }

    func completed() {
        state.withLock {
            guard $0.pending == nil, $0.waiting == nil else { return }
            $0.asks = 0
            $0.disconnected = nil
        }
    }

    func failed(_ error: Error, admitted: Bool, producedOutput: Bool, retryAfter: Int?) -> Error {
        let normalized = ProviderFailure.normalize(error, admitted: admitted)
        return state.withLock { state -> Error in
            let failure: Error
            if let diagnostic = normalized as? ProviderFailure.Diagnostic {
                failure = ProviderFailure.Diagnostic(cause: diagnostic.cause, detail: diagnostic.detail,
                    deadlineExpired: diagnostic.deadlineExpired, admitted: diagnostic.admitted, repair: diagnostic.repair,
                    tries: state.asks + 1, retryAfter: [diagnostic.retryAfter, retryAfter].compactMap { $0 }.max(),
                    unreached: diagnostic.unreached)
            } else { failure = normalized }
            guard !once, ProviderRecoveryPolicy.unanswered(failure) else {
                state.disconnected = nil
                return failure
            }
            if producedOutput { state.disconnected = nil }
            if state.disconnected == nil, ProviderFailure.classify(failure) != .overloaded { state.disconnected = Date() }
            let asked = (failure as? ProviderFailure.Diagnostic)?.retryAfter ?? 0
            state.pending = Unanswered(cause: failure, ask: state.asks + 2, seconds: max(asked, Self.spacing(state.asks)))
            state.asks += 1
            return failure
        }
    }

    func waitedBeforeRequest(_ call: LLMCall, requiresNetworkPath: Bool) async throws -> Bool {
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
        let waiting = state.withLock { state -> Task<Result<Void, Error>, Never>? in
            if let waiting = state.waiting { return waiting }
            let pending = state.pending
            guard pending != nil || (requiresNetworkPath && !NetworkSense.reachable) else { return nil }
            state.pending = nil
            let waiting = Task { await self.wait(pending, call: call, requiresNetworkPath: requiresNetworkPath) }
            state.waiting = waiting
            return waiting
        }
        if let waiting {
            call.replyWork?.own(waiting)
            let result = await withTaskCancellationHandler { await waiting.value } onCancel: { waiting.cancel() }
            state.withLock { $0.waiting = nil }
            try result.get()
            if call.asker != nil, let since = state.withLock({ $0.disconnected }) {
                call.turn?[HeldNote.self]?.waited(since: since, reason: "connection interrupted")
            }
        }
        try Task.checkCancellation()
        if call.replyWork?.isStopped == true { throw CancellationError() }
        return waiting != nil
    }

    private func wait(_ pending: Unanswered?, call: LLMCall, requiresNetworkPath: Bool) async -> Result<Void, Error> {
        do {
            try Task.checkCancellation()
            if let pending {
                let detail: String
                if let repair = (pending.cause as? ProviderFailure.Diagnostic)?.repair {
                    detail = repair.message
                } else if ProviderFailure.classify(pending.cause) == .overloaded {
                    detail = "The model is busy. I’ll try again."
                } else if ProviderFailure.unreached(pending.cause) {
                    detail = "I can’t reach the model. Check the connection on this Mac."
                } else {
                    detail = "I lost the connection. I’ll try again."
                }
                await ProviderWire.status(kind: "provider.reconnecting", detail: detail,
                    facts: ["cause": .string(ProviderFailure.diagnosticDescription(pending.cause)), "attempt": .int(Int64(pending.ask))], call: call)
                try await Task.sleep(for: .seconds(pending.seconds))
            }
            if requiresNetworkPath {
                try await NetworkSense.returns { [self] in
                    if once { throw ProviderFailure.Diagnostic(cause: .offline, detail: "No network path.", unreached: true) }
                    let since = Date()
                    state.withLock { if $0.disconnected == nil { $0.disconnected = since } }
                    await ProviderWire.status(kind: "provider.waiting", detail: "I’ll continue when this Mac reconnects.",
                        facts: ["on": .string("network path"), "since": .string(NativeTimestampFormat.plainZulu(since))], call: call)
                }
            }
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

    public func answered<Answer>(_ ask: (LLMCall) async throws -> Answer) async throws -> Answer {
        let recovery = providerRecovery ?? ProviderRecovery()
        var call = self
        call.providerRecovery = recovery
        while true {
            do { return try await ask(call) }
            catch {
                guard recovery.asksAgain, !Task.isCancelled else { throw error }
            }
        }
    }
}
