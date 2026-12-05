import Foundation
import NativeAgentCore
// Blueprint: | `ResponsesWire.swift` | Responses request and stream decoder binding |

struct ResponsesWire: ProviderWireCodec {
    let request: URLRequest
    let model: String
    let profile: any HTTPProviderProfile
    let call: LLMCall
    let label: String
    let errorPrefix: String
    var substitutedFrom: String? = nil

    func consume(_ events: ProviderEvents, _ continuation: ReplyStream.Continuation, started: UInt64) async throws {
        try await ChatGPTTransport.consumeResponsesStream(events: events, request: request, model: model,
            providerId: profile.providerId, telemetry: profile.telemetry, requestStartNs: started,
            substitutedFrom: substitutedFrom, providerLabel: label, errorPrefix: errorPrefix,
            networkError: { profile.connectionError($0, request: request) },
            continuation: continuation, call: call)
    }
}
