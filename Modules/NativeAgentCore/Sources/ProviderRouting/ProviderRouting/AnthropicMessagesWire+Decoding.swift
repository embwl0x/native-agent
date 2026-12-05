import Dispatch
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AnthropicMessagesWire+Decoding.swift` | Anthropic native and marker message stream consumption |

extension AnthropicMessagesWire {
    private static func equivalentToolInput(_ lhs: JSONValue, _ rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.int(let integer), .double(let number)), (.double(let number), .int(let integer)):
            return Int64(exactly: number) == integer
        case (.array(let left), .array(let right)):
            return left.count == right.count && zip(left, right).allSatisfy { equivalentToolInput($0.0, $0.1) }
        case (.object(let left), .object(let right)):
            return left.count == right.count && left.allSatisfy { key, value in
                guard let other = right[key] else { return false }
                return equivalentToolInput(value, other)
            }
        default:
            return lhs == rhs
        }
    }

    func consume(_ events: ProviderEvents, _ continuation: ReplyStream.Continuation, started requestStartNs: UInt64) async throws {
        let providerId = profile.providerId
        let substitutedFrom: String?
        var markerEnd: AnthropicOAuthTransport.CallBlockEnd?
        let label: String
        switch payload {
        case .native:
            substitutedFrom = nil
            label = providerId + ": native tools"
        case .markers(let from, let endsCalls):
            substitutedFrom = from
            if endsCalls { markerEnd = .init() }
            label = "Anthropic OAuth"
        }
        var usage = LLMUsage()
        var ttftMs: Int?
        // A tool-only response is valid; only absence of both text and calls is empty.
        var yieldedSemanticOutput = false
        var lastStopReason: String?
        var contentBlocks: [Int: String] = [:]
        // The open tool name distinguishes a tool block from text/thinking so their stop events cannot close a call.
        var openToolId: String?
        var openToolName: String?
        var openToolInput: Data?
        var openToolJSON = ""
        var pendingToolCalls: [LLMStreamToolCall] = []
        // Thinking text and signatures are valid only together; accumulate them per block and bind completed replay to every confirmed sibling call.
        var openThinkingType: String?
        var openThinkingText = ""
        var openThinkingSignature = ""
        var openThinkingData: String?
        var thinkingBlocks: [AnthropicThinkingBlock] = []

        func commitToolCalls(terminal: Bool, stopReason: String?) async throws -> Bool {
            var committed = false
            while let call = pendingToolCalls.first {
                if call.inputJSON.isEmpty && !terminal { break }
                let json = call.inputJSON.isEmpty ? Data("{}".utf8) : call.inputJSON
                guard let input = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
                    if !terminal { break }
                    if stopReason != "max_tokens" { throw LLMError.failure(.malformedResponse) }
                    pendingToolCalls.removeFirst()
                    continue
                }
                pendingToolCalls.removeFirst()
                if call.inputJSON.isEmpty,
                   !["end_turn", "tool_use", "stop_sequence", "pause_turn"].contains(stopReason ?? "") { continue }
                let calls = try AnthropicTransport.nativeToolCalls([
                    ["type": "tool_use", "id": call.id, "name": call.name, "input": input]
                ])
                if case .native(let conversation, let thinkingLedger?) = payload, !thinkingBlocks.isEmpty {
                    await thinkingLedger.record(
                        AnthropicThinkingRecord(blocks: thinkingBlocks, conversation: conversation), callIDs: calls.map(\.id))
                }
                committed = true
                for call in calls { continuation.yield(.toolCall(call)) }
            }
            return committed
        }

        func settleClosedBlock(reason: String, error: Error? = nil) async throws {
            try Task.checkCancellation()
            if call.replyWork?.isStopped == true { throw CancellationError() }
            var partial = usage
            partial.outputTokens = nil
            await profile.telemetry.record(call: call, requestBody: request.httpBody, provider: providerId, model: model,
                streaming: true, usage: partial.isEmpty ? nil : partial, ttftMs: ttftMs,
                durationMs: Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000), status: "incomplete",
                substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers, stopReason: reason, errorDetail: error.map(ProviderFailure.diagnosticDescription))
        }

        do {
            for try await sse in events {
                let finished = try await AnthropicTransport.consumeStreamEvent(
                    sse, usage: &usage, stopReason: &lastStopReason, blocks: &contentBlocks,
                    ttftMs: &ttftMs, semanticOutput: &yieldedSemanticOutput,
                    requestStartNs: requestStartNs, requestBody: request.httpBody, provider: providerId,
                    model: model, telemetry: profile.telemetry,
                    malformedFrame: "\(label): malformed stream frame",
                    continuation: continuation, substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers,
                    native: type(of: profile).toolWire == .native, markerEnd: &markerEnd, call: call
                ) { event, obj, stopReason in
                    guard case .native = payload else { return false }
                    switch event {
                    case "message_stop":
                        return try await commitToolCalls(terminal: true, stopReason: stopReason)
                    case "content_block_start":
                        guard let block = obj["content_block"] as? [String: Any] else { return false }
                        let type = block["type"] as? String
                        if type == "thinking" || type == "redacted_thinking" {
                            openThinkingType = type
                            openThinkingText = block["thinking"] as? String ?? ""
                            openThinkingSignature = block["signature"] as? String ?? ""
                            openThinkingData = block["data"] as? String
                        } else if type == "tool_use" {
                            openToolId = block["id"] as? String ?? ""
                            openToolName = block["name"] as? String ?? ""
                            openToolInput = nil
                            if let value = block["input"] {
                                guard let input = value as? [String: Any] else {
                                    throw LLMError.providerError(message: "\(label): tool input at block start is not an object")
                                }
                                if !input.isEmpty {
                                    openToolInput = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
                                }
                            }
                            openToolJSON = ""
                        }
                    case "content_block_delta":
                        guard let delta = obj["delta"] as? [String: Any] else { return false }
                        switch delta["type"] as? String {
                        case "input_json_delta":
                            guard let fragment = delta["partial_json"] as? String else {
                                throw LLMError.providerError(message: "\(label): tool argument fragment is not a string")
                            }
                            openToolJSON += fragment
                            let input = openToolName.map { LLMStreamCallInput(name: $0, input: openToolJSON.utf8) }
                            continuation.yield(input.map(LLMMessageStreamEvent.callInput) ?? .keepAlive)
                        case "thinking_delta":
                            openThinkingText += delta["thinking"] as? String ?? ""
                        case "signature_delta":
                            openThinkingSignature += delta["signature"] as? String ?? ""
                            continuation.yield(.keepAlive)
                        default: break
                        }
                    case "content_block_stop":
                        if let type = openThinkingType {
                            let redacted = type == "redacted_thinking"
                            if redacted || !openThinkingText.isEmpty {
                                AnthropicOAuthTransport.fireThinkingDeltaEvent(redacted ? "[redacted]" : openThinkingText, redacted: redacted, call: call)
                            }
                            thinkingBlocks.append(AnthropicThinkingBlock(
                                type: type, text: openThinkingText,
                                signature: openThinkingSignature.isEmpty ? nil : openThinkingSignature,
                                data: openThinkingData))
                            openThinkingType = nil
                            openThinkingText = ""
                            openThinkingSignature = ""
                            openThinkingData = nil
                        } else if let name = openToolName {
                            // Empty candidates hold later calls in wire order until the terminal verdict.
                            let streamed = Data(openToolJSON.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
                            if let openToolInput, !streamed.isEmpty {
                                guard let initial = try? JSONValue.parse(openToolInput),
                                      let received = try? JSONValue.parse(streamed),
                                      Self.equivalentToolInput(initial, received) else {
                                    throw LLMError.providerError(message: "\(label): streamed tool arguments contradict the block's input object")
                                }
                            }
                            pendingToolCalls.append(LLMStreamToolCall(
                                id: openToolId ?? "", name: name, inputJSON: openToolInput ?? streamed))
                            openToolId = nil
                            openToolName = nil
                            openToolInput = nil
                            openToolJSON = ""
                            return try await commitToolCalls(terminal: false, stopReason: stopReason)
                        }
                    default: break
                    }
                    return false
                }
                if finished { return }
                if markerEnd?.shouldCut == true {
                    try await settleClosedBlock(reason: "call_block_ended")
                    return
                }
            }
            // EOF without message_stop is a truncation, not a clean end.
            throw LLMError.streamTruncated(
                message: "\(label) stream ended without message_stop"
            )
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || call.replyWork?.isStopped == true { throw CancellationError() }
            let cause = ProviderFailure.classify(error)
            if markerEnd?.past != nil, cause == .network || cause == .offline {
                try await settleClosedBlock(reason: "interrupted", error: error)
                return
            }
            if case .native = payload, !(error is any ProviderFailureWrapping), cause == .network {
                pendingToolCalls.removeAll { $0.inputJSON.isEmpty }
                _ = try await commitToolCalls(terminal: true, stopReason: lastStopReason)
            }
            if let err = error as? LLMError { throw err }
            if case .markers = payload { throw mapTransportError(error, fallback: profile.connectionError(error, request: request)) }
            throw mapTransportError(error, fallback: .underlying(message: "stream: \(error)"))
        }
    }
}
