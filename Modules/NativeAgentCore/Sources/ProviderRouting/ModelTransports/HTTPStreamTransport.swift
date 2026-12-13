import Dispatch
import Foundation
import NativeAgentCore
// Blueprint: | `HTTPStreamTransport.swift` | Shared provider HTTP request, bounded diagnostics and stream settlement |

struct HTTPStreamTransport<Wire: ProviderWireCodec>: LLMTransport {
    let profile: any HTTPProviderProfile
    let prepare: @Sendable (ProviderStreamInput) async throws -> Wire
    var reject: @Sendable (Int, String) throws -> Void = { _, _ in }
    var diagnostic: @Sendable (Int, Data, ProviderStreamInput) throws -> Void = { _, _, _ in }

    var providerId: String { profile.providerId }
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        try profile.requestOutputTokens(model: model, call: call)
    }

    func streamMessages(messages: [LLMMessage], system: String?, model: String, tools: [LLMToolSchema]?, call: LLMCall) -> ReplyStream {
        let started = DispatchTime.now().uptimeNanoseconds
        let input = ProviderStreamInput(messages: messages, system: system, model: model, tools: tools, call: call)
        return ReplyStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let wire = try await prepare(input)
                    let (bytes, response): (ProviderHTTPBytes, URLResponse)
                    do {
                        (bytes, response) = try await ProviderWire.open(profile.session, wire.request, call: call, authorize: wire.authorize)
                    } catch {
                        throw mapTransportError(error, fallback: profile.connectionError(error, request: wire.request))
                    }
                    defer { bytes.cancel() }
                    guard let http = response as? HTTPURLResponse else {
                        throw ProviderFailure.Diagnostic(cause: .malformedResponse, detail: "Provider response was not HTTP.")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        try reject(http.statusCode, model)
                        let body = try await ProviderErrorBodyDrain.read(bytes, maxBytes: 4096)
                        try diagnostic(http.statusCode, body, input)
                        try throwIfChatCompletionsError(status: http.statusCode, data: body, response: http)
                    }
                    try await wire.consume(ProviderEvents(bytes, lifetime: call.lifetime), continuation, started: started)
                    bytes.complete()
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
}
