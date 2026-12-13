import Foundation
// Blueprint: | `SSEEventStream.swift` | Iterate async server-sent event frames |

public struct SSEEventStream<Bytes: AsyncSequence & Sendable>: AsyncSequence, Sendable
where Bytes.Element == UInt8 {
    public typealias Element = SSEEvent

    private let bytes: Bytes
    private let lifetime: ProviderRequestLifetime

    public init(_ bytes: Bytes, lifetime: ProviderRequestLifetime) {
        self.bytes = bytes
        self.lifetime = lifetime
    }

    public func makeAsyncIterator() -> AsyncIterator {
        lifetime.admitted?()
        return AsyncIterator(bytes: bytes.makeAsyncIterator(), parser: SSEEventParser(onActivity: lifetime.activity))
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: Bytes.AsyncIterator
        var parser: SSEEventParser
        var finished = false

        public mutating func next() async throws -> SSEEvent? {
            guard !finished else { return nil }
            while let byte = try await bytes.next(isolation: #isolation) {
                if let event = try parser.consume(byte: byte) { return event }
            }
            finished = true
            return parser.finishProviderStream()
        }
    }
}
