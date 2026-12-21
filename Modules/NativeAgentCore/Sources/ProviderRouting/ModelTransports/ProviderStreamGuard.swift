import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `ProviderStreamGuard.swift` | Provider attempt lifetime, output accounting and reconnect settlement |

public enum ProviderStreamGuard {
    public typealias PresentAttempt = @Sendable (_ id: UUID, _ started: Bool) -> Void

    public static func wrap(
        providerId: String, model: String, request: LLMCallTraceRecorder.Receipt, call: LLMCall,
        presentAttempt: PresentAttempt? = nil,
        makeUpstream: @escaping @Sendable (LLMCall) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let recovery = call.providerRecovery ?? ProviderRecovery()
            let recorder = LLMCallTraceRecorder()
            let budget = call.preview ? nil : call.turn?.tokenBudget
            let producer = Task {
                do {
                    var priorFailure: Error?
                    while true {
                        do { try await budget?.beginRequest() }
                        catch let spent as TurnTokenBudget.Spent { throw priorFailure ?? spent }
                        var outputTokens: Int?
                        var mayHaveProducedOutput = false
                        defer { budget?.finishRequest(reportedOutputTokens: outputTokens, mayHaveProducedOutput: mayHaveProducedOutput) }
                        try await recovery.beforeRequest(call)
                        let admitted = Mutex(false)
                        let sending = Mutex(false)
                        let rejected = Mutex(false)
                        let retryAfter = Mutex<Int?>(nil)
                        let attemptWork = budget.map { _ in ProviderReplyWork() }
                        let attemptPresentation = Mutex((started: false, finished: false))
                        let attemptID = presentAttempt.map { _ in UUID() }
                        var wireCall = call
                        if let attemptWork { wireCall.replyWork = attemptWork }
                        let upstreamSending = call.lifetime.sending
                        wireCall.lifetime.sending = {
                            sending.withLock { $0 = true }
                            upstreamSending?()
                        }
                        if let presentAttempt, let attemptID {
                            wireCall.lifetime.transportDispatched = {
                                attemptPresentation.withLock {
                                    guard !$0.started, !$0.finished else { return }
                                    $0.started = true
                                    presentAttempt(attemptID, true)
                                }
                            }
                        }
                        let upstreamAdmission = call.lifetime.admitted
                        wireCall.lifetime.admitted = {
                            admitted.withLock { $0 = true }
                            upstreamAdmission?()
                        }
                        let upstreamResponse = call.lifetime.response
                        wireCall.lifetime.response = { response in
                            if let http = response as? HTTPURLResponse {
                                rejected.withLock { $0 = !(200..<300).contains(http.statusCode) }
                            }
                            retryAfter.withLock { $0 = parseRetryAfterSeconds(from: response) }
                            upstreamResponse?(response)
                        }
                        let held = wireCall
                        try Task.checkCancellation()
                        if call.replyWork?.isStopped == true { throw CancellationError() }
                        let startedAt = ProcessInfo.processInfo.systemUptime
                        let receipt = LLMCallTraceRecorder.Tally(request)
                        var producedOutput = false
                        let terminalError: Error?
                        do {
                            try await withTaskCancellationHandler {
                                try Task.checkCancellation()
                                let upstream = LLMCallTraceRecorder.$requestRecorded.withValue(receipt) { makeUpstream(held) }
                                for try await event in upstream {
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
                            } onCancel: { attemptWork?.stop() }
                            recovery.completed()
                            terminalError = nil
                        } catch {
                            terminalError = Task.isCancelled || held.replyWork?.isStopped == true ? CancellationError() : error
                            attemptWork?.stop()
                        }
                        if attemptWork != nil || attemptID != nil {
                            await settle {
                                await attemptWork?.join()
                                if let presentAttempt, let attemptID {
                                    attemptPresentation.withLock {
                                        $0.finished = true
                                        if $0.started { presentAttempt(attemptID, false) }
                                    }
                                }
                            }
                        }
                        outputTokens = receipt.withLock { $0.wireUsage.outputTokens }
                        mayHaveProducedOutput = terminalError == nil || producedOutput || admitted.withLock { $0 }
                            || (sending.withLock { $0 } && !rejected.withLock { $0 }
                                && !(terminalError.map(ProviderFailure.unreached) ?? false))
                        let failure = terminalError.map {
                            recovery.failed($0, admitted: admitted.withLock { $0 }, retryAfter: retryAfter.withLock { $0 })
                        }
                        if failure.map({ recovery.unsent($0) }) != true {
                            await recorder.recordEnd(call: held, provider: providerId, model: model,
                                startedAt: startedAt, receipt: receipt, error: terminalError)
                        }
                        if let failure {
                            try Task.checkCancellation()
                            if call.replyWork?.isStopped == true { throw CancellationError() }
                            if producedOutput || failure is ProviderRecovery.Stopped || failure is CancellationError
                                || ProviderRecoveryPolicy.reconnect(failure) == nil { throw failure }
                            priorFailure = failure
                            continue
                        }
                        break
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            call.replyWork?.own(producer, stop: { if budget != nil { producer.cancel() } })
            continuation.onTermination = { _ in producer.cancel() }
        }
    }
}
