import Foundation
import NativeAgentCore
// Blueprint: | `ProviderWireCodec.swift` | Streaming wire codec, provider events and reply stream |

typealias ProviderEvents = SSEEventStream<ProviderHTTPBytes>
typealias ReplyStream = AsyncThrowingStream<LLMMessageStreamEvent, Error>

protocol ProviderWireCodec: Sendable {
    var request: URLRequest { get }
    var authorize: (@Sendable () throws -> Void)? { get }
    func consume(_ events: ProviderEvents, _ continuation: ReplyStream.Continuation, started: UInt64) async throws
}

extension ProviderWireCodec {
    var authorize: (@Sendable () throws -> Void)? { nil }
}
