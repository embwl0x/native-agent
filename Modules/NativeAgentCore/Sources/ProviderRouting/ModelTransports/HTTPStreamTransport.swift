import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `HTTPStreamTransport.swift` | Shared provider HTTP request, bounded diagnostics, one resend without refused thoughts and stream settlement |

struct HTTPStreamTransport<Wire: ProviderWireCodec>: LLMTransport {
    let profile: any HTTPProviderProfile
    let prepare: @Sendable (ProviderStreamInput) async throws -> Wire
    var reject: @Sendable (Int, String) throws -> Void = { _, _ in }
    var diagnostic: @Sendable (Int, Data, ProviderStreamInput) throws -> Void = { _, _, _ in }

    var providerId: String { profile.providerId }
    var requiresNetworkPath: Bool { ProviderWire.requiresNetworkPath(profile.address) }
    func openConnection() async { await profile.connect() }
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        try profile.requestOutputTokens(model: model, call: call)
    }

    func streamMessages(messages: [LLMMessage], system: String?, model: String, tools: [LLMToolSchema]?, call: LLMCall) -> ReplyStream {
        let beginning = DispatchTime.now().uptimeNanoseconds
        let input = ProviderStreamInput(messages: messages, system: system, model: model, tools: tools, call: call)
        return ReplyStream { continuation in
            let task = Task {
                do {
                    LLMCallTraceRecorder.recordReasoningHeld(in: messages)
                    var input = input
                    var started = beginning
                    while try await !answer(input, continuation, started: started) {
                        started = DispatchTime.now().uptimeNanoseconds
                        input.messages = input.messages.map(\.withoutReasoning)
                        input.thoughtsRefused = true
                        continuation.yield(.reasoningRefused)
                    }
                    continuation.finish()
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: mapTransportError(error, fallback: .underlying(message: "stream: \(error)")))
                }
            }
            call.replyWork?.own(task)
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func answer(_ input: ProviderStreamInput, _ continuation: ReplyStream.Continuation, started: UInt64) async throws -> Bool {
        let call = input.call
        try Task.checkCancellation()
        call.sentCredential?.reset()
        let wire = try await prepare(input)
        let outgoing = try profile.outgoing(wire.request)
        let root = profile.telemetry.diagnosticDataRoot(call: call)
        PlanUse.sending(outgoing, provider: providerId, root: root, call: call)
        let (bytes, response): (ProviderHTTPBytes, URLResponse)
        do {
            (bytes, response) = try await ProviderWire.open(profile.session, outgoing, call: call, owner: wire.owner, authorize: wire.authorize)
        } catch {
            throw mapTransportError(error, fallback: profile.connectionError(error, request: wire.request))
        }
        defer { bytes.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: "Provider response was not HTTP.")
        }
        try ProviderFailure.checkNetworkAccess(http)
        if let notice = PlanUse.read(http, root: root) { await ProviderWire.credits(notice, call: call) }
        if !(200..<300).contains(http.statusCode) {
            try reject(http.statusCode, input.model)
            let body = try await ProviderErrorBodyDrain.read(bytes, provider: providerId, maxBytes: 4096)
            if providerId == "openrouter", let result = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let usage = result["usage"] as? [String: Any] { LLMCallTraceRecorder.captureCharge(usage) }
            if Self.refusesThoughts(http.statusCode, body, input) {
                if let receipt = LLMCallTraceRecorder.requestRecorded {
                    let refused = receipt.withLock { value in
                        let prior = value
                        value = .init()
                        value.requestCharacters = prior.requestCharacters
                        value.pictureTokens = prior.pictureTokens
                        value.recordsSessionUsage = prior.recordsSessionUsage
                        value.reasoningHeld = prior.reasoningHeld
                        return prior
                    }
                    await profile.telemetry.recordEnd(call: call, provider: providerId, model: input.model,
                        receipt: .init(refused), error: LLMError.providerError(message: "The provider refused the earlier reasoning."))
                }
                return false
            }
            try diagnostic(http.statusCode, body, input)
            let error = ProviderFailure.errorObject(body)
            let detail = error.map(ProviderFailure.wireDetail) ?? String(decoding: body, as: UTF8.self)
            let wait = ProviderWait(from: http, error: error)
            let cause = ProviderFailure.http(status: http.statusCode, detail: detail, retryAfter: wait?.seconds,
                                             provider: providerId, error: error, timing: wait?.timing, spent: wait?.spent == true)
            throw ProviderFailure.Diagnostic(cause: cause, detail: "HTTP \(http.statusCode): \(detail)", retryAfter: wait?.seconds)
        }
        try await wire.consume(ProviderEvents(bytes, lifetime: call.lifetime), continuation, started: started)
        bytes.complete()
        return true
    }

    private static func refusesThoughts(_ status: Int, _ body: Data, _ input: ProviderStreamInput) -> Bool {
        let held = input.messages.reduce(0) { $0 + $1.reasoningCount }
        let detail = ProviderFailure.wireDetail(body)
        guard status == 400, held > 0,
              ["different conversation", "thinking", "thought", "reasoning", "signature", "encrypted"].contains(where: detail.lowercased().contains)
        else { return false }
        TurnTraceBus.fireFromContext(kind: "provider.thoughtsRefused", surface: input.call.surface, payload: .object([
            "model": .string(input.model), "dropped": .int(Int64(held)),
            "detail": .string(String(ContextSecretContentPolicy.redactedFragment(detail).prefix(400))),
        ]), turn: input.call.turn)
        return true
    }
}
