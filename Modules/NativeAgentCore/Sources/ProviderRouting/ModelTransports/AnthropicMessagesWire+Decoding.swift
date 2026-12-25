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
        var yieldedSemanticOutput = false
        var lastStopReason: String?
        var contentBlocks: [Int: String] = [:]
        var openToolId: String?
        var openToolName: String?
        var openToolInput: Data?
        var openToolJSON = ""
        var pendingToolCalls: [(thoughts: [LLMReasoning], call: LLMStreamToolCall)] = []
        var openThinkingType: String?
        var openThinkingText = ""
        var openThinkingSignature = ""
        var openThinkingData: String?
        var thoughts: [LLMReasoning] = []
        var replyThread = thread
        var replyText = ""
        let native = if case .native = payload { call.admission?.capabilities?.toolWire != .textMarkers } else { false }

        func threadReplyText() throws {
            guard !replyText.isEmpty else { return }
            try replyThread?.add(["type": "text", "text": replyText], role: "assistant")
            replyText = ""
        }

        func commitToolCalls(terminal: Bool, stopReason: String?) throws -> Bool {
            var committed = false
            while let (thoughts, call) = pendingToolCalls.first {
                if call.inputJSON.isEmpty && !terminal { break }
                let json = call.inputJSON.isEmpty ? Data("{}".utf8) : call.inputJSON
                guard (try? JSONSerialization.jsonObject(with: json)) is [String: Any] else {
                    if !terminal { break }
                    if stopReason != "max_tokens" { throw LLMError.failure(.malformedResponse) }
                    pendingToolCalls.removeFirst()
                    continue
                }
                pendingToolCalls.removeFirst()
                if call.inputJSON.isEmpty,
                   !["end_turn", "tool_use", "stop_sequence", "pause_turn"].contains(stopReason ?? "") { continue }
                guard call.id.trimmedNonEmpty != nil, call.name.trimmedNonEmpty != nil else {
                    throw LLMError.failure(.malformedResponse)
                }
                committed = true
                for thought in thoughts { continuation.yield(.reasoning(thought)) }
                continuation.yield(.toolCall(LLMStreamToolCall(id: call.id, name: call.name, inputJSON: json)))
            }
            return committed
        }

        func settleClosedBlock(reason: String, error: Error? = nil) async throws {
            try Task.checkCancellation()
            if call.replyWork?.isStopped == true { throw CancellationError() }
            await profile.telemetry.record(call: call, provider: providerId, model: model,
                streaming: true, usage: usage.isEmpty ? nil : usage, ttftMs: ttftMs,
                durationMs: Int((DispatchTime.now().uptimeNanoseconds &- requestStartNs) / 1_000_000), status: "incomplete",
                substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers, stopReason: reason, errorDetail: error.map(ProviderFailure.diagnosticDescription))
        }

        do {
            for try await sse in events {
                let finished = try await AnthropicTransport.consumeStreamEvent(
                    sse, usage: &usage, stopReason: &lastStopReason, blocks: &contentBlocks,
                    ttftMs: &ttftMs, semanticOutput: &yieldedSemanticOutput,
                    requestStartNs: requestStartNs, provider: providerId,
                    model: model, telemetry: profile.telemetry,
                    malformedFrame: "\(label): malformed stream frame",
                    continuation: continuation, substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers,
                    native: native, markerEnd: &markerEnd, call: call,
                    beforeText: { text in
                        if replyThread != nil { replyText += text }
                        for thought in thoughts { continuation.yield(.reasoning(thought)) }
                        thoughts = []
                    }
                ) { event, obj, stopReason in
                    switch event {
                    case "message_stop":
                        return try commitToolCalls(terminal: true, stopReason: stopReason)
                    case "content_block_start":
                        guard let block = obj["content_block"] as? [String: Any] else { return false }
                        let type = block["type"] as? String
                        if type == "thinking" || type == "redacted_thinking" {
                            openThinkingType = type
                            openThinkingText = block["thinking"] as? String ?? ""
                            openThinkingSignature = block["signature"] as? String ?? ""
                            openThinkingData = block["data"] as? String
                        } else if type == "tool_use", native {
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
                            guard native else { return false }
                            guard let fragment = delta["partial_json"] as? String else {
                                throw LLMError.providerError(message: "\(label): tool argument fragment is not a string")
                            }
                            openToolJSON += fragment
                            if let openToolName { continuation.yield(.callInput(LLMStreamCallInput(name: openToolName, input: openToolJSON.utf8))) }
                        case "thinking_delta":
                            openThinkingText += delta["thinking"] as? String ?? ""
                        case "signature_delta":
                            openThinkingSignature += delta["signature"] as? String ?? ""
                        default: break
                        }
                    case "content_block_stop":
                        if let type = openThinkingType {
                            guard let block = AnthropicThinkingBlock(type: type, text: openThinkingText,
                                    signature: openThinkingSignature.isEmpty ? nil : openThinkingSignature, data: openThinkingData) else {
                                throw LLMError.failure(.malformedResponse)
                            }
                            try threadReplyText()
                            if let replyThread {
                                thoughts.append(LLMReasoning(provider: providerId, model: model,
                                    item: try JSONSerialization.data(withJSONObject: block.wireBlock, options: [.sortedKeys]),
                                    prefix: replyThread.digest))
                            }
                            openThinkingType = nil
                            openThinkingText = ""
                            openThinkingSignature = ""
                            openThinkingData = nil
                        } else if let name = openToolName {
                            let streamed = Data(openToolJSON.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
                            if let openToolInput, !streamed.isEmpty {
                                guard let initial = try? JSONValue.parse(openToolInput),
                                      let received = try? JSONValue.parse(streamed),
                                      Self.equivalentToolInput(initial, received) else {
                                    throw LLMError.providerError(message: "\(label): streamed tool arguments contradict the block's input object")
                                }
                            }
                            let input = openToolInput ?? streamed
                            pendingToolCalls.append((thoughts, LLMStreamToolCall(id: openToolId ?? "", name: name, inputJSON: input)))
                            thoughts = []
                            try threadReplyText()
                            if replyThread != nil, let block = try? AnthropicTransport.anthropicBlock(.toolUse(
                                id: openToolId ?? "", name: name, inputJSON: input.isEmpty ? Data("{}".utf8) : input)) {
                                try replyThread?.add(block, role: "assistant")
                            }
                            openToolId = nil
                            openToolName = nil
                            openToolInput = nil
                            openToolJSON = ""
                            return try commitToolCalls(terminal: false, stopReason: stopReason)
                        }
                    default: break
                    }
                    return false
                }
                if finished { return }
                if markerEnd?.shouldCut == true, call.preview || call.turn?.tokenBudget == nil {
                    try await settleClosedBlock(reason: "call_block_ended")
                    return
                }
            }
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
                pendingToolCalls.removeAll { $0.call.inputJSON.isEmpty }
                _ = try commitToolCalls(terminal: true, stopReason: lastStopReason)
            }
            if let err = error as? LLMError { throw err }
            if case .markers = payload { throw mapTransportError(error, fallback: profile.connectionError(error, request: request)) }
            throw mapTransportError(error, fallback: .underlying(message: "stream: \(error)"))
        }
    }
}
