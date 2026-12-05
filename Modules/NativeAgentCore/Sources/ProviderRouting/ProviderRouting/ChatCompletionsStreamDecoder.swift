import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `ChatCompletionsStreamDecoder.swift` | `ChatCompletionsStreamDecoder`: checked stream terminals and fragments |

/// Root errors precede choices so the provider's cause survives. Calls retain wire order and require a terminal verdict and complete arguments.
public struct ChatCompletionsStreamDecoder {
    private let providerLabel: String
    public enum ReasoningMode: String, Sendable {
        case none
        case content = "reasoning_content"
        case details = "reasoning_details"
        case callExtra = "extra_content"
    }
    private let mode: ReasoningMode

    private struct Accum { var id = ""; var name = ""; var arguments = ""; var extra: [String: JSONValue] = [:] }
    private var toolAccum: [Int: Accum] = [:]
    private var toolOrder: [Int] = []

    /// EOF without the DONE sentinel is truncation.
    public private(set) var sawDone = false
    private var reasoning = ""
    private var details: [[String: JSONValue]] = []
    public private(set) var usage: LLMUsage?
    public private(set) var reachedLengthLimit = false
    private var terminalBoundaryReason: LLMToolBoundaryReason?
    private var streamError: Error?
    private var refusalText = ""
    private var terminalFinishReason: String?
    public var toolBoundaryReason: LLMToolBoundaryReason? {
        reachedLengthLimit ? .outputLimit : terminalBoundaryReason
    }

    public init(providerLabel: String, mode: ReasoningMode = .none) {
        self.providerLabel = providerLabel
        self.mode = mode
    }


    /// Read failures share EOF's finalizer; cancellation and provider verdicts remain errors rather than permission to execute retained calls.
    mutating func consume<Events: AsyncSequence>(
        _ events: Events, continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation,
        request: URLRequest, providerID: String, model: String,
        started: UInt64, telemetry: LLMCallTraceRecorder, call: LLMCall,
        replay: ChatReasoningReplay? = nil
    ) async throws where Events.Element == SSEEvent {
        var ttftMs: Int?
        var sawContent = false
        var reply = ""
        do {
            for try await event in events {
                try Task.checkCancellation()
                let frame = try consume(payload: event.data)
                if frame.isDone { break }
                if ttftMs == nil, frame.content != nil || frame.toolCallDeltaCount > 0 {
                    ttftMs = Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000)
                }
                if frame.reasoningMoved, mode != .details || frame.toolCallDeltaCount == 0 { continuation.yield(.keepAlive) }
                let toolMovement: LLMMessageStreamEvent? = frame.toolCallDeltaCount == 0 ? nil
                    : frame.callInput.map(LLMMessageStreamEvent.callInput) ?? .keepAlive
                if providerID == "xai_oauth_direct", let toolMovement { continuation.yield(toolMovement) }
                if let content = frame.content {
                    sawContent = sawContent || content.contains(where: { !$0.isWhitespace })
                    reply += content
                    continuation.yield(.textDelta(content))
                }
                if providerID != "xai_oauth_direct" {
                    if let toolMovement { continuation.yield(toolMovement) }
                } else if frame.finishReason == "tool_calls" || frame.finishReason == "stop" {
                    continuation.yield(.keepAlive)
                }
            }
        } catch {
            try Task.checkCancellation()
            let cause = ProviderFailure.classify(error)
            guard cause == .network || cause == .offline else { throw error }
            streamError = error
            terminalBoundaryReason = .interrupted
        }
        try Task.checkCancellation()
        let terminal = Result {
            try finalizedToolCalls(providerID: providerID, sawContent: sawContent,
                                   allowsSilentCompletion: call.allowsSilentCompletion)
        }
        let terminalError: Error? = switch terminal {
        case .success: streamError
        case .failure(let error): error
        }
        await telemetry.record(call: call,
            requestBody: request.httpBody, replayCharacters: replay?.characters ?? 0, provider: providerID, model: model, streaming: true,
            usage: usage, ttftMs: ttftMs,
            durationMs: Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000),
            status: toolBoundaryReason != nil ? "incomplete" : (terminalError == nil ? "ok" : "failed"),
            stopReason: toolBoundaryReason?.rawValue, errorDetail: terminalError.map(ProviderFailure.diagnosticDescription)
        )
        let completed = try terminal.get()
        if let replay, !completed.isEmpty {
            let value: JSONValue? = switch mode {
            case .none: nil
            case .content: reasoning.isEmpty ? nil : .string(reasoning)
            case .details: details.isEmpty ? nil : .array(details.map(JSONValue.object))
            case .callExtra: callExtras.isEmpty ? nil : .object(callExtras)
            }
            try await replay.record(value, calls: completed)
        }
        await replay?.settle(reply: completed.isEmpty ? reply : nil)
        for call in completed { continuation.yield(.toolCall(call)) }
        if let reason = toolBoundaryReason { continuation.yield(.toolBoundary(reason)) }
        if let streamError { throw streamError }
    }

    public struct DecodedFrame: Sendable, Equatable {
        public var isDone = false
        public var content: String?
        public var reasoningMoved = false
        public var toolCallDeltaCount = 0
        public var callInput: LLMStreamCallInput?
        public var finishReason: String?
    }

    public mutating func consume(payload: String) throws -> DecodedFrame {
        var frame = DecodedFrame()
        if payload.isEmpty { return frame }
        if payload == "[DONE]" {
            sawDone = true
            if !refusalText.isEmpty { terminalBoundaryReason = .refusal }
            frame.isDone = true
            return frame
        }
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse,
                detail: "\(providerLabel): malformed Chat Completions stream frame")
        }
        try throwIfChatCompletionsProviderError(root)
        // Usage rides either the dedicated final empty-choices frame or the last delta frame itself — capture it wherever it appears.
        if let usageObj = root["usage"] as? [String: Any] {
            usage = LLMUsage.fromOpenAIChatCompletions(usageObj)
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let choice = choices.first else {
            return frame
        }
        try throwIfChatCompletionsProviderError(choice)
        frame.finishReason = choice["finish_reason"] as? String
        if let reason = frame.finishReason { terminalFinishReason = reason }
        if frame.finishReason == "length" { reachedLengthLimit = true }
        if frame.finishReason == "content_filter" { terminalBoundaryReason = .refusal }
        guard let delta = choice["delta"] as? [String: Any] else {
            return frame
        }
        if let thought = delta["reasoning_content"] as? String, !thought.isEmpty {
            if mode == .content { reasoning += thought }
            frame.reasoningMoved = true
        }
        if mode == .details {
            if let thought = delta["reasoning"] as? String, !thought.isEmpty { frame.reasoningMoved = true }
            if let blocks = delta["reasoning_details"] as? [[String: Any]], !blocks.isEmpty {
                frame.reasoningMoved = true
                for block in blocks { appendDetail(block.mapValues(JSONValue.init(fromFoundation:))) }
            }
        }
        if let content = delta["content"] as? String, !content.isEmpty {
            frame.content = content
        }
        if let refusal = delta["refusal"] as? String, !refusal.isEmpty {
            refusalText += refusal
            frame.content = (frame.content ?? "") + refusal
        }
        if frame.finishReason != nil, !refusalText.isEmpty { terminalBoundaryReason = .refusal }
        if let calls = delta["tool_calls"] as? [[String: Any]] {
            frame.toolCallDeltaCount = calls.count
            for raw in calls {
                let index = try slot(for: raw)
                if toolAccum[index] == nil {
                    toolAccum[index] = Accum()
                    toolOrder.append(index)
                }
                // Mutate in place so each fragment does not copy the growing arguments.
                if let id = raw["id"] as? String, !id.isEmpty {
                    guard toolAccum[index]?.id.isEmpty != false || toolAccum[index]?.id == id else {
                        throw LLMError.providerError(message: "\(providerLabel): tool index changed call identity")
                    }
                    toolAccum[index, default: Accum()].id = id
                }
                if let function = raw["function"] as? [String: Any] {
                    if let name = function["name"] as? String, !name.isEmpty {
                        guard toolAccum[index]?.name.isEmpty != false || toolAccum[index]?.name == name else {
                            throw LLMError.providerError(message: "\(providerLabel): tool call changed function name")
                        }
                        toolAccum[index, default: Accum()].name = name
                    }
                    if let value = function["arguments"], !(value is NSNull) {
                        guard let args = value as? String else {
                            throw LLMError.providerError(message: "\(providerLabel): tool argument fragment is not a string")
                        }
                        toolAccum[index, default: Accum()].arguments += args
                    }
                }
                if mode == .callExtra, let extra = raw["extra_content"] as? [String: Any] {
                    toolAccum[index, default: Accum()].extra.merge(extra.mapValues(JSONValue.init(fromFoundation:))) { $1 }
                }
                if let call = toolAccum[index], !call.name.isEmpty {
                    frame.callInput = LLMStreamCallInput(name: call.name, input: call.arguments.utf8)
                }
            }
        }
        return frame
    }

    private mutating func appendDetail(_ block: [String: JSONValue]) {
        let id = block["id"]?.nonemptyString
        let index = block["index"]?.nonnegativeInt64
        let fragments = ["text", "summary", "data"]
        guard id != nil || index != nil, let slot = details.lastIndex(where: { previous in
            let type = block["type"]?.stringValue ?? previous["type"]?.stringValue
            let sameID = id != nil && previous["id"] == block["id"]
            let sameIndex = type != "reasoning.encrypted" && index != nil && previous["index"] == block["index"]
            return sameID || (sameIndex && (id == nil || previous["id"]?.nonemptyString == nil))
        }), details[slot]["signature"]?.nonemptyString == nil, block.allSatisfy({ key, value in
            guard let old = details[slot][key], old != .null, value != .null, old != value else { return true }
            if key == "signature", old == .string("") { return true }
            return fragments.contains(key) && old.stringValue != nil && value.stringValue != nil
        }) else { details.append(block); return }
        for (key, value) in block {
            if fragments.contains(key), case .string(let delta) = value, case .string(let start)? = details[slot][key] {
                details[slot][key] = .string(start + delta)
            } else if details[slot][key] == nil || value != .null { details[slot][key] = value }
        }
    }

    private var callExtras: [String: JSONValue] {
        var extras: [String: JSONValue] = [:]
        for call in toolAccum.values where !call.id.isEmpty && !call.extra.isEmpty { extras[call.id] = .object(call.extra) }
        return extras
    }

    /// A wire index or call ID establishes association; array position never does.
    private mutating func slot(for raw: [String: Any]) throws -> Int {
        if let value = raw["index"] {
            guard let explicit = value as? Int, explicit >= 0 else {
                throw LLMError.providerError(message: "\(providerLabel): invalid tool index")
            }
            return explicit
        }
        let id = (raw["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let id, let known = toolOrder.first(where: { toolAccum[$0]?.id == id }) {
            return known
        }
        guard id != nil else {
            throw LLMError.providerError(message: "\(providerLabel): tool fragment has neither an index nor a call ID; repair the provider stream")
        }
        let (next, overflow) = (toolAccum.keys.max() ?? -1).addingReportingOverflow(1)
        guard !overflow else {
            throw LLMError.providerError(message: "\(providerLabel): tool index space exhausted")
        }
        return next
    }

    /// Return committed calls with their boundary, or retain the read failure when no calls survived. Wire provider IDs preserve existing diagnostics.
    mutating func finalizedToolCalls(
        providerID: String,
        sawContent: Bool,
        allowsSilentCompletion: Bool
    ) throws -> [LLMStreamToolCall] {
        if !refusalText.isEmpty { terminalBoundaryReason = .refusal }
        if terminalBoundaryReason == .refusal {
            guard sawContent else {
                throw ProviderFailure.Diagnostic(cause: .refused,
                    detail: refusalText.isEmpty ? "\(providerID): content_filter" : refusalText)
            }
            return []
        }
        if !sawDone && toolBoundaryReason == nil {
            terminalBoundaryReason = .interrupted
            streamError = LLMError.streamTruncated(message: "\(providerID) stream ended without [DONE]")
        }
        var completed: [LLMStreamToolCall] = []
        for index in toolOrder {
            guard let call = toolAccum[index] else { continue }
            let name = call.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = call.id
            let arguments = call.arguments
            guard !id.isEmpty, !name.isEmpty,
                  (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is [String: Any] else {
                if toolBoundaryReason == nil {
                    throw LLMError.providerError(
                        message: "\(providerLabel): incomplete tool call (call ID, name and object arguments are required); repair the provider stream")
                }
                continue
            }
            completed.append(LLMStreamToolCall(id: id, name: call.name, inputJSON: Data(arguments.utf8)))
        }
        if completed.isEmpty, let streamError { throw streamError }
        // A finished stream the turn allowed to be silent is silence, unless its finish reason says it was cut short. Providers differ in how they end
        // an empty answer (OpenRouter's Gemini sends [DONE] with no stop reason), so only a truncation or refusal reason makes empty a failure.
        let cutShort = terminalFinishReason.map { ["length", "content_filter", "max_tokens", "error"].contains($0.lowercased()) } ?? false
        let silentCompletion = allowsSilentCompletion && sawDone && !cutShort
        if !sawContent && completed.isEmpty && toolBoundaryReason == nil && !silentCompletion {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse,
                detail: "\(providerID) stream produced no content ([DONE], empty)"
            )
        }
        return completed
    }
}


/// Both completion lanes reject provider errors before reading message/delta, including errors carried by a choice rather than the root envelope.
private func throwIfChatCompletionsProviderError(_ object: [String: Any]) throws {
    if let error = object["error"] as? [String: Any] {
        throw ProviderFailure.wireError(error)
    }
    if object["error"] is String {
        throw ProviderFailure.wireError(object)
    }
    if object["finish_reason"] as? String == "error" {
        throw ProviderFailure.Diagnostic(cause: .overloaded,
            detail: "Provider ended this completion with finish_reason=error but supplied no error details. Check provider status before trying again.")
    }
}





func applyStreamingLLMHeaders(to request: inout URLRequest) {
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue("NativeAgent (Darwin)", forHTTPHeaderField: "User-Agent")
}

func mapTransportError(_ error: Error, fallback: @autoclosure () -> LLMError) -> Error {
    if error is CancellationError { return CancellationError() }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled, Task.isCancelled {
        return CancellationError()
    }
    if error is any ProviderFailureWrapping { return error }
    if let failure = ProviderFailure.classify(error) {
        return ProviderFailure.Diagnostic(
            cause: failure,
            detail: ProviderFailure.diagnosticDescription(error),
            deadlineExpired: nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
        )
    }
    return ProviderFailure.normalize(fallback())
}

func throwIfChatCompletionsError(
    status: Int,
    data: Data,
    response: URLResponse? = nil
) throws {
    guard !(200..<300).contains(status) else { return }
    let detail = ProviderFailure.wireDetail(data)
    let retryAfter = parseRetryAfterSeconds(from: response)
    throw ProviderFailure.Diagnostic(cause: .http(
        status: status,
        detail: detail,
        retryAfter: retryAfter
    ), detail: "HTTP \(status): \(detail)", retryAfter: retryAfter)
}

/// Retry-After admits RFC 7231 seconds/date forms; an unknown delay supplies no clock.
func parseRetryAfterSeconds(from response: URLResponse?, now: Date = Date()) -> Int? {
    guard let http = response as? HTTPURLResponse else { return nil }
    guard
        let raw = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
        !raw.isEmpty
    else { return nil }
    if let secs = Int(raw) { return secs >= 0 ? secs : nil }
    // HTTP-date is the alternate RFC 7231 form.
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.timeZone = TimeZone(identifier: "GMT")
    fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    if let date = fmt.date(from: raw) {
        let delta = date.timeIntervalSince(now).rounded(.up)
        guard delta.isFinite, delta < Double(Int.max) else { return nil }
        if delta <= 0 { return 0 }
        return Int(delta)
    }
    return nil
}

func providerErrorDetail(_ data: Data, maxBytes: Int = 400) -> String? {
    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let err = obj["error"] as? [String: Any], let m = err["message"] as? String, !m.isEmpty {
            return String(m.prefix(maxBytes))
        }
        if let m = obj["error"] as? String, !m.isEmpty { return String(m.prefix(maxBytes)) }
        if let m = obj["message"] as? String, !m.isEmpty { return String(m.prefix(maxBytes)) }
    }
    let raw = String(decoding: data.prefix(maxBytes), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return raw.isEmpty ? nil : raw
}

func transientNetworkError(_ error: Error, provider: String, host: String?, operation: String) -> LLMError {
    .transient(message: "\(provider) \(operation) failed\(host.map { " for \($0)" } ?? ""): \(String(ProviderFailure.diagnosticDescription(error).prefix(400)))")
}

func substitutionTrace(requested: String?, coerced: String) -> String? {
    guard let r = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else {
        return nil
    }
    return r == coerced ? nil : r
}
