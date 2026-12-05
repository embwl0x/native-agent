import Foundation
import NativeAgentCore
// Blueprint: | `ProviderWireCodec.swift` | Streaming wire codec, provider events and reply stream |

typealias ProviderEvents = SSEEventStream<ProviderHTTPBytes>
typealias ReplyStream = AsyncThrowingStream<LLMMessageStreamEvent, Error>

protocol ProviderWireCodec: Sendable {
    var request: URLRequest { get }
    func consume(_ events: ProviderEvents, _ continuation: ReplyStream.Continuation, started: UInt64) async throws
}
