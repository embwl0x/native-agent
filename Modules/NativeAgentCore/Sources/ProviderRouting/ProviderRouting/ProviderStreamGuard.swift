import NativeAgentCore
import Synchronization
// Blueprint: | `ProviderStreamGuard.swift` | Guarded provider stream lifetime and reconnect settlement |

public enum ProviderStreamGuard {
    public static func wrap(
        makeUpstream: @escaping @Sendable (LLMCall) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>, call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let provider = call.admission?.provider
            let recovery = call.turn?.providerRecovery.flatMap { $0.serves(provider) ? $0 : nil } ?? ProviderRecovery()
            let producer = Task {
                do {
                    while true {
                        let reconnecting = try await recovery.beforeRequest(call)
                        let admitted = Mutex(false)
                        let retryAfter = Mutex<Int?>(nil)
                        var wireCall = call
                        let upstreamAdmission = call.lifetime.admitted
                        wireCall.lifetime.admitted = {
                            admitted.withLock { $0 = true }
                            upstreamAdmission?()
                        }
                        let upstreamResponse = call.lifetime.response
                        wireCall.lifetime.response = { response in
                            retryAfter.withLock { $0 = parseRetryAfterSeconds(from: response) }
                            upstreamResponse?(response)
                        }
                        let held = wireCall
                        var producedOutput = false
                        do {
                            try Task.checkCancellation()
                            if held.replyWork?.isStopped == true { throw CancellationError() }
                            for try await event in makeUpstream(held) {
                                try Task.checkCancellation()
                                switch event {
                                case .textDelta(let text): if !text.isEmpty { producedOutput = true }
                                case .toolCall: producedOutput = true
                                case .keepAlive, .callInput, .toolBoundary, .replyTextSettled: break
                                }
                                continuation.yield(event)
                            }
                            try Task.checkCancellation()
                            if held.replyWork?.isStopped == true { throw CancellationError() }
                            recovery.completed(reconnecting: reconnecting)
                            continuation.finish()
                            return
                        } catch {
                            try Task.checkCancellation()
                            if held.replyWork?.isStopped == true { throw CancellationError() }
                            let failure = recovery.failed(error, admitted: admitted.withLock { $0 }, retryAfter: retryAfter.withLock { $0 })
                            if producedOutput || failure is ProviderRecovery.Stopped || failure is CancellationError
                                || ProviderRecoveryPolicy.reconnect(failure) == nil { throw failure }
                            // The reconnect is its own upstream attempt: the failed one's row stays, and the request's receipt opens
                            // again so the attempt that answers records its usage, first output and row.
                            LLMCallTraceRecorder.requestRecorded?.withLock { $0.recorded = false }
                        }
                    }
                } catch { continuation.finish(throwing: error) }
            }
            call.replyWork?.own(producer, stop: {})
            continuation.onTermination = { _ in producer.cancel() }
        }
    }
}
