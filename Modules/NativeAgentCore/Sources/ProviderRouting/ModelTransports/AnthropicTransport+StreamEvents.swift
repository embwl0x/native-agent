import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AnthropicTransport+StreamEvents.swift` | Anthropic content-block admission and native message event decoding |

extension AnthropicTransport {
    static func validateContentBlockEvent(
        _ object: [String: Any], event: String, blocks: inout [Int: String]
    ) throws {
        guard ["content_block_start", "content_block_delta", "content_block_stop"].contains(event) else { return }
        guard let index = object["index"] as? Int, index >= 0 else {
            throw LLMError.failure(.malformedResponse)
        }
        if event == "content_block_start" {
            guard blocks.isEmpty, let block = object["content_block"] as? [String: Any],
                  let type = block["type"] as? String else { throw LLMError.failure(.malformedResponse) }
            blocks[index] = type
        } else {
            guard let type = blocks[index] else { throw LLMError.failure(.malformedResponse) }
            if event == "content_block_stop" {
                blocks.removeValue(forKey: index)
            } else {
                guard let delta = object["delta"] as? [String: Any] else { throw LLMError.failure(.malformedResponse) }
                let expected: String?
                switch delta["type"] as? String {
                case "text_delta": expected = "text"
                case "thinking_delta", "signature_delta": expected = "thinking"
                case "input_json_delta": expected = "tool_use"
                default: expected = nil
                }
                if let expected, type != expected { throw LLMError.failure(.malformedResponse) }
            }
        }
    }

    static func consumeStreamEvent(
        _ sse: SSEEvent, usage: inout LLMUsage, stopReason: inout String?,
        blocks: inout [Int: String], ttftMs: inout Int?, semanticOutput: inout Bool,
        requestStartNs: UInt64,
        requestBody: Data?, provider: String, model: String, telemetry: LLMCallTraceRecorder,
        malformedFrame: String, continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation,
        substitutedFrom: String? = nil, cacheMarkers: [LLMCacheMarker]? = nil,
        native: Bool, markerEnd: inout AnthropicOAuthTransport.CallBlockEnd?,
        call: LLMCall, payload: (String, [String: Any], String?) async throws -> Bool
    ) async throws -> Bool {
        try Task.checkCancellation()
        if sse.data.isEmpty || sse.data == "[DONE]" { return false }
        let data = Data(sse.data.utf8)
        let object: [String: Any]
        do {
            guard let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: malformedFrame)
            }
            object = decoded
        } catch {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: malformedFrame)
        }
        let type = object["type"] as? String ?? ""
        let event = type.isEmpty ? (sse.event ?? "") : type
        let closingTool = event == "content_block_stop" && blocks.values.first == "tool_use"
        try validateContentBlockEvent(object, event: event, blocks: &blocks)
        if event == "message_stop", !blocks.isEmpty { throw LLMError.failure(.malformedResponse) }
        var thinking: String?
        var redacted = false
        var output = false
        switch event {
        case "error":
            throw ProviderFailure.wireError(object["error"] as? [String: Any] ?? [:])
        case "message_start":
            let message = object["message"] as? [String: Any]
            var initial = LLMUsage.fromAnthropic(message?["usage"] as? [String: Any])
            initial.outputTokens = nil
            usage.merge(initial)
            LLMCallTraceRecorder.captureUsage(usage)
        case "message_delta":
            usage.merge(LLMUsage.fromAnthropic(object["usage"] as? [String: Any]))
            LLMCallTraceRecorder.captureUsage(usage)
            if let delta = object["delta"] as? [String: Any], let stop = delta["stop_reason"] as? String {
                stopReason = stop
            }
        case "content_block_start":
            let block = object["content_block"] as? [String: Any]
            let type = block?["type"] as? String
            redacted = type == "redacted_thinking"
            if redacted { thinking = "[redacted]" }
            if native, type == "thinking" {
                thinking = (block?["thinking"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            }
            output = thinking != nil || (native && type == "tool_use")
        case "content_block_delta":
            let delta = object["delta"] as? [String: Any] ?? [:]
            switch delta["type"] as? String {
            case "text_delta":
                if let text = delta["text"] as? String, !text.isEmpty {
                    output = true
                    semanticOutput = semanticOutput || text.contains(where: { !$0.isWhitespace })
                    if markerEnd != nil { markerEnd?.yield(text, to: continuation, turn: call.turn) }
                    else { continuation.yield(.textDelta(text)) }
                }
            case "thinking_delta":
                thinking = (delta["thinking"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                output = thinking != nil
            case "input_json_delta": output = native
            default: break
            }
        case "content_block_stop": output = native && closingTool
        default: break
        }
        if output, ttftMs == nil {
            ttftMs = Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000)
        }
        if let thinking {
            if !native { AnthropicOAuthTransport.fireThinkingDeltaEvent(thinking, redacted: redacted, call: call) }
            continuation.yield(.keepAlive)
        }
        let produced = try await payload(event, object, stopReason)
        semanticOutput = semanticOutput || produced
        guard event == "message_stop" else { return false }
        let boundary = LLMToolBoundaryReason(stopReason: stopReason)
        let silentCompletion = call.allowsSilentCompletion && stopReason == "end_turn"
        let mismatch: (any Error)? = stopReason == "schema_enforcement_failed"
            ? ProviderFailure.Diagnostic(cause: .malformedResponse,
                detail: "\(provider): a tool call did not match its schema (stop_reason=schema_enforcement_failed)") : nil
        let terminalError = mismatch ?? (boundary != .outputLimit && !semanticOutput && !silentCompletion
            ? FirstPartyExecutionControls.anthropicEmptyStreamError(
                providerID: provider, stopReason: stopReason, boundary: boundary, expectedOutput: "answer text or tool call") : nil)
        let status = switch boundary {
        case .outputLimit: "incomplete"
        case .refusal: "failed"
        default: terminalError == nil ? "ok" : "failed"
        }
        await telemetry.record(call: call, requestBody: requestBody, provider: provider, model: model,
            streaming: true, usage: usage.isEmpty ? nil : usage, ttftMs: ttftMs,
            durationMs: Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000),
            status: status,
            substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers,
            stopReason: stopReason)
        if let terminalError { throw terminalError }
        if let boundary {
            continuation.yield(.toolBoundary(boundary))
        }
        return true
    }
}
