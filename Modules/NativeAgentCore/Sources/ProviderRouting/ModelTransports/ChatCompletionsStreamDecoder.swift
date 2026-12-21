import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `ChatCompletionsStreamDecoder.swift` | `ChatCompletionsStreamDecoder`: checked stream terminals and fragments |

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

    public private(set) var sawDone = false
    private var reasoning = ""
    private var details: [[String: JSONValue]] = []
    public private(set) var usage: LLMUsage?
    public private(set) var reachedLengthLimit = false
    private var terminalBoundaryReason: LLMToolBoundaryReason?
    private var streamError: Error?
    private var sawContent = false
    private var refusalText = ""
    private var terminalFinishReason: String?
    public var toolBoundaryReason: LLMToolBoundaryReason? {
        reachedLengthLimit ? .outputLimit : terminalBoundaryReason
    }

    public init(providerLabel: String, mode: ReasoningMode = .none) {
        self.providerLabel = providerLabel
        self.mode = mode
    }


    mutating func consume<Events: AsyncSequence>(
        _ events: Events, continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation,
        request: URLRequest, providerID: String, model: String,
        started: UInt64, telemetry: LLMCallTraceRecorder, call: LLMCall,
        replay: ChatReasoningReplay? = nil, sentToolCallIDs: Set<String>? = nil
    ) async throws where Events.Element == SSEEvent {
        var ttftMs: Int?
        var reply = ""
        do {
            try await consumeFrames(events, providerID: providerID) { [mode] frame in
                if ttftMs == nil, frame.content != nil || frame.toolCallDeltaCount > 0 {
                    ttftMs = Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000)
                }
                if frame.reasoningMoved, mode != .details || frame.toolCallDeltaCount == 0 { continuation.yield(.keepAlive) }
                let toolMovement: LLMMessageStreamEvent? = frame.toolCallDeltaCount == 0 ? nil
                    : frame.callInput.map(LLMMessageStreamEvent.callInput) ?? .keepAlive
                if providerID == "xai_oauth_direct", let toolMovement { continuation.yield(toolMovement) }
                if let content = frame.content {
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
            let calls = try finalizedToolCalls(providerID: providerID, allowsSilentCompletion: call.allowsSilentCompletion)
            if var seen = sentToolCallIDs, !calls.allSatisfy({ seen.insert($0.id).inserted }) {
                throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: "\(providerLabel) returned a duplicate tool call ID.")
            }
            return calls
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
        try consume(payload: payload, providerID: nil)
    }

    private mutating func consume(payload: String, providerID: String?) throws -> DecodedFrame {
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
        if let usageObj = root["usage"] as? [String: Any] {
            var captured = usage ?? LLMUsage()
            captured.merge(providerID == "deepseek" ? LLMUsage.fromDeepSeekChatCompletions(usageObj) : LLMUsage.fromOpenAIChatCompletions(usageObj))
            usage = captured
            LLMCallTraceRecorder.captureUsage(captured)
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let choice = choices.first else {
            return frame
        }
        try throwIfChatCompletionsProviderError(choice)
        frame.finishReason = choice["finish_reason"] as? String
        if let reason = frame.finishReason { terminalFinishReason = reason }
        if frame.finishReason == "length" || frame.finishReason == "max_tokens" { reachedLengthLimit = true }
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

    private mutating func consumeFrames<Events: AsyncSequence>(
        _ events: Events, providerID: String, onFrame: (DecodedFrame) -> Void = { _ in }
    ) async throws where Events.Element == SSEEvent {
        for try await event in events {
            try Task.checkCancellation()
            let frame = try consume(payload: event.data, providerID: providerID)
            if frame.isDone { break }
            if let content = frame.content, !sawContent {
                sawContent = content.contains(where: { !$0.isWhitespace })
            }
            onFrame(frame)
        }
    }

    mutating func requireCompleteResponse<Events: AsyncSequence>(
        _ events: Events, providerID: String
    ) async throws where Events.Element == SSEEvent {
        try await consumeFrames(events, providerID: providerID)
        try Task.checkCancellation()
        _ = try finalizedToolCalls(providerID: providerID, allowsSilentCompletion: false)
        if let streamError { throw streamError }
        if terminalBoundaryReason == .refusal { throw refusal(providerID: providerID) }
        if let reason = toolBoundaryReason {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: "\(providerID) stream ended with \(reason.rawValue)")
        }
    }

    private func refusal(providerID: String) -> ProviderFailure.Diagnostic {
        .init(cause: .refused, detail: refusalText.isEmpty ? "\(providerID): content_filter" : refusalText)
    }

    private mutating func finalizedToolCalls(
        providerID: String,
        allowsSilentCompletion: Bool
    ) throws -> [LLMStreamToolCall] {
        if providerID == "deepseek", let reason = terminalFinishReason,
           reason == "insufficient_system_resource" || reason == "aborted" {
            throw ProviderFailure.Diagnostic(cause: .overloaded, detail: "\(providerLabel) ended generation with finish_reason=\(reason).")
        }
        if !refusalText.isEmpty { terminalBoundaryReason = .refusal }
        if terminalBoundaryReason == .refusal {
            guard sawContent else { throw refusal(providerID: providerID) }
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
        let cutShort = terminalFinishReason.map { ["length", "content_filter", "max_tokens", "error"].contains($0.lowercased()) } ?? false
        let silentCompletion = allowsSilentCompletion && sawDone && !cutShort
        if !sawContent && completed.isEmpty && toolBoundaryReason == nil && !silentCompletion {
            throw ProviderFailure.Diagnostic(cause: .emptyCompletion,
                detail: "\(providerID) stream produced no content ([DONE], empty)"
            )
        }
        return completed
    }
}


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

func substitutionTrace(requested: String?, coerced: String) -> String? {
    guard let r = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else {
        return nil
    }
    return r == coerced ? nil : r
}
