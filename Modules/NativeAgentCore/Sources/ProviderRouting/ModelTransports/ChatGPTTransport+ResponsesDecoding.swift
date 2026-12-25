import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatGPTTransport+ResponsesDecoding.swift` | `ChatGPTTransport`: `consumeResponsesStream`, `incompleteReasonText`, `incompleteNote` |

extension ChatGPTTransport {
    static func consumeResponsesStream(
        events: ProviderEvents,
        request req: URLRequest,
        model: String,
        providerId: String,
        telemetry: LLMCallTraceRecorder,
        requestStartNs: UInt64,
        substitutedFrom: String? = nil,
        providerLabel: String,
        errorPrefix: String,
        networkError: (Error) -> LLMError,
        continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation, call: LLMCall
    ) async throws {
        let state = ResponsesStreamState(requestStartNs: requestStartNs, provider: providerId, model: model, continuation: continuation)
        let root = telemetry.diagnosticDataRoot(call: call)
        try await readResponsesStream(
            events, state: state, providerLabel: providerLabel, errorPrefix: errorPrefix, networkError: networkError, call: call, root: root
        )
        try await finishResponsesStream(
            state, request: req, model: model, providerId: providerId, telemetry: telemetry,
            substitutedFrom: substitutedFrom, providerLabel: providerLabel, call: call
        )
    }

    private final class ResponsesStreamState {
        struct PendingCall {
            var callId: String
            var name: String
            var args: String
        }
        var creditNotice: String?
        var pendingByItemId: [String: PendingCall] = [:]
        var replyTextSettled = false
        var sawFunctionCall = false
        var yieldedToolCall = false
        var hasAnswerText = false
        var refused = false
        var capturedUsage: LLMUsage?
        var ttftMs: Int?
        var incompleteReason: String?
        var terminalError: Error?
        var refusalTextByPart: [String: String] = [:]
        var thoughts: [LLMReasoning] = []
        let requestStartNs: UInt64
        let provider: String
        let model: String
        let continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation

        init(requestStartNs: UInt64, provider: String, model: String, continuation: AsyncThrowingStream<LLMMessageStreamEvent, Error>.Continuation) {
            self.requestStartNs = requestStartNs
            self.provider = provider
            self.model = model
            self.continuation = continuation
        }

        func hold(reasoning item: [String: Any]) throws {
            guard let encrypted = item["encrypted_content"] as? String, !encrypted.isEmpty else { return }
            let kept: [String: Any] = ["type": "reasoning", "summary": item["summary"] as? [Any] ?? [], "encrypted_content": encrypted]
            thoughts.append(LLMReasoning(provider: provider, model: model,
                item: try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])))
        }

        func yieldThoughts() {
            for thought in thoughts { continuation.yield(.reasoning(thought)) }
            thoughts = []
        }

        func resumeReply() {
            if replyTextSettled {
                replyTextSettled = false
                continuation.yield(.replyTextSettled(false))
            }
        }

        func stampTTFT() {
            if ttftMs == nil {
                ttftMs = Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000)
            }
        }

        func yieldToolCall(id: String, name: String, args: String, providerLabel: String) throws {
            let arguments = Data(args.utf8)
            guard !id.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (try? JSONSerialization.jsonObject(with: arguments)) is [String: Any] else {
                throw LLMError.providerError(
                    message: "\(providerLabel): incomplete function call; a call ID, name and object arguments are required. Repair the provider stream.")
            }
            sawFunctionCall = true
            yieldedToolCall = true
            resumeReply()
            stampTTFT()
            yieldThoughts()
            continuation.yield(.toolCall(LLMStreamToolCall(
                id: id,
                name: name,
                inputJSON: arguments
            )))
        }
    }

    private static func processPayload(
        _ pdata: Data, state: ResponsesStreamState, providerLabel: String, errorPrefix: String, root: URL
    ) throws -> Bool {
        let continuation = state.continuation
        if pdata.isEmpty { return false }
        guard let event = try? JSONSerialization.jsonObject(with: pdata) as? [String: Any] else {
            throw ProviderFailure.Diagnostic(cause: .malformedResponse,
                detail: "\(providerLabel): malformed Responses stream frame")
        }
        let etype = event["type"] as? String ?? ""
        if etype == "codex.rate_limits" {
            state.creditNotice = PlanUse.read(event, root: root)
            return false
        }
        let respObj = event["response"] as? [String: Any]
        if let usage = respObj?["usage"] as? [String: Any],
           ["response.completed", "response.done", "response.incomplete", "response.failed", "error"].contains(etype) {
            var captured = state.capturedUsage ?? LLMUsage()
            captured.merge(LLMUsage.fromOpenAIResponses(usage))
            state.capturedUsage = captured
            LLMCallTraceRecorder.captureUsage(captured)
        }
        if etype == "response.refusal.delta" || etype == "response.refusal.done" { state.refused = true }
        var textDelta: String?
        if etype == "response.output_text.delta" {
            textDelta = event["delta"] as? String
        } else if etype == "response.refusal.delta" || etype == "response.refusal.done",
                  let itemId = event["item_id"] as? String,
                  let contentIndex = event["content_index"] as? Int {
            let part = "\(itemId):\(contentIndex)"
            if etype == "response.refusal.delta", let delta = event["delta"] as? String {
                state.refusalTextByPart[part, default: ""].append(delta)
                textDelta = delta
            } else if let refusal = event["refusal"] as? String {
                let streamed = state.refusalTextByPart[part] ?? ""
                if refusal.hasPrefix(streamed) {
                    textDelta = String(refusal.dropFirst(streamed.count))
                }
                state.refusalTextByPart[part] = refusal
            }
        }
        if let delta = textDelta {
            if !delta.isEmpty {
                state.hasAnswerText = state.hasAnswerText || delta.contains(where: { !$0.isWhitespace })
                state.resumeReply()
                state.stampTTFT()
                state.yieldThoughts()
                continuation.yield(.textDelta(delta))
            }
        } else if etype == "response.output_item.added" {
            if let item = event["item"] as? [String: Any],
               (item["type"] as? String) == "function_call" {
                guard let id = item["id"] as? String, !id.isEmpty else {
                    throw LLMError.providerError(message: "\(providerLabel): function-call item has no item ID")
                }
                state.sawFunctionCall = true
                state.resumeReply()
                state.stampTTFT()
                guard let callId = item["call_id"] as? String, !callId.isEmpty,
                      let name = item["name"] as? String, !name.isEmpty,
                      state.pendingByItemId[id] == nil else {
                    throw LLMError.providerError(message: "\(providerLabel): invalid or duplicate function-call identity in output_item.added")
                }
                if let arguments = item["arguments"], !(arguments is String) {
                    throw LLMError.providerError(message: "\(providerLabel): added function-call arguments are not a string")
                }
                let args = (item["arguments"] as? String) ?? ""
                state.pendingByItemId[id] = ResponsesStreamState.PendingCall(callId: callId, name: name, args: args)
            }
        } else if etype == "response.function_call_arguments.delta" {
            state.sawFunctionCall = true
            state.resumeReply()
            if let id = event["item_id"] as? String,
               let delta = event["delta"] as? String {
                state.stampTTFT()
                guard state.pendingByItemId[id] != nil else {
                    throw LLMError.providerError(message: "\(providerLabel): function-call arguments arrived before their item identity")
                }
                state.pendingByItemId[id]?.args.append(delta)
                if let pending = state.pendingByItemId[id] {
                    continuation.yield(.callInput(LLMStreamCallInput(name: pending.name, input: pending.args.utf8)))
                }
            } else {
                throw LLMError.providerError(message: "\(providerLabel): function-call delta has no item ID or arguments")
            }
        } else if etype == "response.output_item.done" {
            if let item = event["item"] as? [String: Any], item["type"] as? String == "reasoning" {
                try state.hold(reasoning: item)
            }
            if let item = event["item"] as? [String: Any],
               (item["type"] as? String) == "message",
               state.ttftMs != nil, !state.sawFunctionCall, !state.replyTextSettled {
                state.replyTextSettled = true
                continuation.yield(.replyTextSettled(true))
            }
            if let item = event["item"] as? [String: Any],
               (item["type"] as? String) == "function_call" {
                guard let id = item["id"] as? String, !id.isEmpty else {
                    throw LLMError.providerError(message: "\(providerLabel): function-call item has no item ID")
                }
                guard let pending = state.pendingByItemId[id],
                      let callID = item["call_id"] as? String, callID == pending.callId,
                      let name = item["name"] as? String, name == pending.name,
                      let arguments = item["arguments"] as? String,
                      pending.args.isEmpty || pending.args == arguments else {
                    throw LLMError.providerError(
                        message: "\(providerLabel): function-call completion lacks or contradicts its registered identity/arguments")
                }
                try state.yieldToolCall(id: callID, name: name, args: arguments, providerLabel: providerLabel)
                state.pendingByItemId.removeValue(forKey: id)
            }
        } else if etype == "error" || etype == "response.failed" || ((etype == "response.completed" || etype == "response.done")
            && respObj?["status"] as? String == "failed") {
            let error = event["error"] as? [String: Any] ?? respObj?["error"] as? [String: Any] ?? event
            let kind = etype == "error" ? "error" : "response failed"
            let detail = Self.backendErrorDescription(error, event: event, fallback: kind)
            state.terminalError = ProviderFailure.wireError(error, provider: state.provider, detail: "\(errorPrefix) \(kind): \(detail)")
            return true
        } else if etype == "response.completed" || etype == "response.done" {
            let status = respObj?["status"]
            let completed = respObj != nil && (status as? String == "completed"
                || (etype == "response.completed" && status == nil))
            if status as? String == "incomplete" {
                state.incompleteReason = Self.incompleteReasonText(from: event)
            } else if status as? String == "cancelled" {
                let reason = (respObj?["error"] as? [String: Any])?["message"] as? String ?? "no reason given"
                state.terminalError = LLMError.providerError(message: "\(providerLabel): response cancelled: \(reason)")
            } else if !completed {
                state.terminalError = ProviderFailure.Diagnostic(cause: .malformedResponse,
                    detail: "\(providerLabel): invalid Responses completion event")
            }
            return true
        } else if etype == "response.incomplete" {
            state.incompleteReason = Self.incompleteReasonText(from: event)
            return true
        }
        return false
    }

    private nonisolated(nonsending) static func readResponsesStream(
        _ events: ProviderEvents, state: ResponsesStreamState,
        providerLabel: String, errorPrefix: String, networkError: (Error) -> LLMError, call: LLMCall, root: URL
    ) async throws {
        do {
            for try await sse in events {
                try Task.checkCancellation()
                if sse.isDone { break }
                if try processPayload(sse.payload, state: state, providerLabel: providerLabel, errorPrefix: errorPrefix, root: root) { return }
                if let notice = state.creditNotice.take() { await ProviderWire.credits(notice, call: call) }
            }
        } catch let err as LLMError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as any ProviderFailureWrapping {
            throw error
        } catch {
            throw mapTransportError(error, fallback: networkError(error))
        }
        throw LLMError.streamTruncated(message: "\(providerLabel) stream ended without terminal event")
    }

    private nonisolated(nonsending) static func finishResponsesStream(
        _ state: ResponsesStreamState, request req: URLRequest, model: String, providerId: String,
        telemetry: LLMCallTraceRecorder, substitutedFrom: String?, providerLabel: String, call: LLMCall
    ) async throws {
        let requestStartNs = state.requestStartNs
        let continuation = state.continuation
        if let reason = state.incompleteReason {
            await telemetry.record(call: call,
                provider: providerId,
                model: model,
                streaming: true,
                usage: state.capturedUsage,
                ttftMs: state.ttftMs,
                durationMs: Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000),
                status: "incomplete",
                substitutedFrom: substitutedFrom,
                stopReason: reason
            )
            try Task.checkCancellation()
            if reason == "max_output_tokens" || reason == "max_tokens" {
                continuation.yield(.toolBoundary(.outputLimit))
                return
            }
            throw LLMError.providerError(message: Self.incompleteNote(reason))
        }
        let error: Error? = if let failure = state.terminalError {
            failure
        } else if !state.pendingByItemId.isEmpty {
            LLMError.providerError(message: "\(providerLabel): response ended before function-call completion; no unfinished call was emitted")
        } else if state.refused, !state.hasAnswerText {
            ProviderFailure.Diagnostic(cause: .refused,
                detail: "\(providerLabel): response refused without answer text")
        } else if !state.hasAnswerText, !state.yieldedToolCall, !call.allowsSilentCompletion {
            ProviderFailure.Diagnostic(cause: .emptyCompletion,
                detail: "\(providerLabel) stream produced no content (terminal event, empty)"
            )
        } else { nil }
        let durationMs = Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000)
        await telemetry.record(call: call,
            provider: providerId,
            model: model,
            streaming: true,
            usage: state.capturedUsage,
            ttftMs: state.ttftMs,
            durationMs: durationMs,
            status: error != nil ? "failed" : (state.refused ? "incomplete" : "ok"),
            substitutedFrom: substitutedFrom,
            stopReason: state.refused && error == nil ? "refusal" : nil,
            errorDetail: error.map(ProviderFailure.diagnosticDescription)
        )
        try Task.checkCancellation()
        if let error { throw error }
        if state.refused { continuation.yield(.toolBoundary(.refusal)) }
    }

    static func incompleteReasonText(from event: [String: Any]) -> String {
        let response = event["response"] as? [String: Any]
        let details = response?["incomplete_details"] as? [String: Any]
        if let reason = details?["reason"] as? String, !reason.isEmpty { return reason }
        return "unspecified"
    }

    static func incompleteNote(_ reason: String) -> String {
        switch reason {
        case "content_filter":
            return "The provider stopped this response because of its content policy."
        default:
            return "The model did not finish its response. Please try again."
        }
    }
}
