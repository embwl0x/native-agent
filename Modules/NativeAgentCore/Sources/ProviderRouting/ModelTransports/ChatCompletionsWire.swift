import Foundation
import NativeAgentCore
// Blueprint: | `ChatCompletionsWire.swift` | Chat Completions request and stream decoder binding |

struct ChatCompletionsWire: ProviderWireCodec {
    let request: URLRequest
    let label: String
    let model: String
    let profile: any HTTPProviderProfile
    let call: LLMCall
    var owner: String? = nil
    var reasoning: ChatReasoningReplay?
    var sentToolCallIDs: Set<String>? = nil
    var authorize: (@Sendable () throws -> Void)? = nil

    func consume(_ events: ProviderEvents, _ continuation: ReplyStream.Continuation, started: UInt64) async throws {
        var decoder = ChatCompletionsStreamDecoder(providerLabel: label, mode: reasoning?.mode ?? .none)
        try await decoder.consume(events, continuation: continuation, providerID: profile.providerId,
            model: model, started: started, telemetry: profile.telemetry, call: call, replay: reasoning, sentToolCallIDs: sentToolCallIDs)
    }
}
