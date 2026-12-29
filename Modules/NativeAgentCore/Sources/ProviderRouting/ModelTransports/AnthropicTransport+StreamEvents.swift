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
        provider: String, model: String, telemetry: LLMCallTraceRecorder,
        malformedFrame: String, continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation,
        substitutedFrom: String? = nil, cacheMarkers: [LLMCacheMarker]? = nil,
        native: Bool, markerEnd: inout AnthropicOAuthTransport.CallBlockEnd?,
        call: LLMCall, beforeText: (String) -> Void, payload: (String, [String: Any], String?) throws -> Bool
    ) async throws -> Bool {
        try Task.checkCancellation()
        let data = sse.payload
        if data.isEmpty || sse.isDone { return false }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: malformedFrame)
        }
        let type = object["type"] as? String ?? ""
        let event = type.isEmpty ? (sse.event ?? "") : type
        let closingTool = event == "content_block_stop" && blocks.values.first == "tool_use"
        try validateContentBlockEvent(object, event: event, blocks: &blocks)
        if event == "message_stop", !blocks.isEmpty { throw LLMError.failure(.malformedResponse) }
        var output = false
        switch event {
        case "error":
            throw ProviderFailure.wireError(object["error"] as? [String: Any] ?? object, provider: provider)
        case "message_start":
            let message = object["message"] as? [String: Any]
            var initial = LLMUsage.fromAnthropic(message?["usage"] as? [String: Any])
            initial.outputTokens = nil
            initial.reasoningOutputTokens = nil
            usage.merge(initial)
            LLMCallTraceRecorder.captureUsage(usage)
        case "message_delta":
            usage.merge(LLMUsage.fromAnthropic(object["usage"] as? [String: Any]))
            LLMCallTraceRecorder.captureUsage(usage)
            if let delta = object["delta"] as? [String: Any], let stop = delta["stop_reason"] as? String {
                stopReason = stop
            }
        case "content_block_start", "content_block_delta":
            let start = event == "content_block_start"
            let block = object[start ? "content_block" : "delta"] as? [String: Any]
            let kind = block?["type"] as? String
            output = native && kind == (start ? "tool_use" : "input_json_delta")
            if kind == (start ? "text" : "text_delta"), let text = block?["text"] as? String, !text.isEmpty {
                output = true
                semanticOutput = semanticOutput || text.contains(where: { !$0.isWhitespace })
                if markerEnd?.past == nil { beforeText(text) }
                if markerEnd != nil { markerEnd?.yield(text, to: continuation, turn: call.turn) }
                else { continuation.yield(.textDelta(text)) }
            }
        case "content_block_stop": output = native && closingTool
        default: break
        }
        if output, ttftMs == nil {
            ttftMs = Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000)
        }
        let produced = try payload(event, object, stopReason)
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
        await telemetry.record(call: call, provider: provider, model: model,
            streaming: true, usage: usage.isEmpty ? nil : usage, ttftMs: ttftMs,
            durationMs: Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000),
            status: status,
            substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers,
            stopReason: stopReason, errorDetail: terminalError.map(ProviderFailure.diagnosticDescription)
                ?? (boundary == .refusal ? "\(provider) refused the request." : nil))
        if let terminalError { throw terminalError }
        if let boundary {
            continuation.yield(.toolBoundary(boundary))
        }
        return true
    }
}
