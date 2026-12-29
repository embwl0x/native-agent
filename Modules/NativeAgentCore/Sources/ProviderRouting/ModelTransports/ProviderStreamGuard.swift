import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `ProviderStreamGuard.swift` | Provider attempt lifetime, every sign of life as movement, output accounting and the next ask of an unanswered request |

public enum ProviderStreamGuard {
    public typealias PresentAttempt = @Sendable (_ id: UUID, _ started: Bool) -> Void

    public static func wrap(
        providerId: String, model: String, request: LLMCallTraceRecorder.Receipt, call: LLMCall,
        requiresNetworkPath: Bool, readmit: @escaping @Sendable () async throws -> Void,
        presentAttempt: PresentAttempt? = nil,
        makeUpstream: @escaping @Sendable (LLMCall) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let recovery = call.providerRecovery ?? ProviderRecovery()
            let recorder = LLMCallTraceRecorder()
            let budget = call.preview ? nil : call.turn?.tokenBudget
            let producer = Task {
                do {
                    var waited = false
                    while true {
                        call.sentCredential?.reset()
                        if waited { try await readmit() }
                        do { try await budget?.beginRequest() }
                        catch let spent as TurnTokenBudget.Spent { throw recovery.refused(by: spent) }
                        var outputTokens: Int?
                        var mayHaveProducedOutput = false
                        defer { budget?.finishRequest(reportedOutputTokens: outputTokens, mayHaveProducedOutput: mayHaveProducedOutput) }
                        waited = try await recovery.waitedBeforeRequest(call, requiresNetworkPath: requiresNetworkPath)
                        if waited { continue }
                        await call.lifetime.asking?()
                        let admitted = Mutex(false)
                        let sending = Mutex(false)
                        let rejected = Mutex(false)
                        let retryAfter = Mutex<Int?>(nil)
                        let heard = Mutex<ContinuousClock.Instant?>(nil)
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
                        wireCall.lifetime.activity = {
                            let now = ContinuousClock.now
                            let isQuiet = heard.withLock { last -> Bool in
                                if let last, now - last < .seconds(1) { return false }
                                last = now
                                return true
                            }
                            if isQuiet { continuation.yield(.keepAlive) }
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
                            retryAfter.withLock { $0 = ProviderWait(from: response)?.seconds }
                            upstreamResponse?(response)
                        }
                        let held = wireCall
                        try Task.checkCancellation()
                        if call.replyWork?.isStopped == true { throw CancellationError() }
                        var attempt = request
                        attempt.startedAt = .now
                        let receipt = LLMCallTraceRecorder.Tally(attempt)
                        var producedOutput = false
                        let terminalError: Error?
                        do {
                            try await withTaskCancellationHandler {
                                try Task.checkCancellation()
                                let upstream = LLMCallTraceRecorder.$requestRecorded.withValue(receipt) { makeUpstream(held) }
                                for try await event in upstream {
                                    try Task.checkCancellation()
                                    heard.withLock { $0 = ContinuousClock.now }
                                    producedOutput = producedOutput || event.producesOutput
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
                        let unsent = !admitted.withLock { $0 } && terminalError.map(ProviderFailure.unreached) == true
                        mayHaveProducedOutput = terminalError == nil || producedOutput || admitted.withLock { $0 }
                            || (sending.withLock { $0 } && !rejected.withLock { $0 } && !unsent)
                        let failure = terminalError.map {
                            recovery.failed($0, admitted: admitted.withLock { $0 }, producedOutput: producedOutput,
                                            retryAfter: retryAfter.withLock { $0 })
                        }
                        if !unsent {
                            await recorder.recordEnd(call: held, provider: providerId, model: model,
                                receipt: receipt, error: terminalError)
                        }
                        if let failure {
                            try Task.checkCancellation()
                            if call.replyWork?.isStopped == true { throw CancellationError() }
                            guard recovery.asksAgain, !producedOutput else { throw failure }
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
