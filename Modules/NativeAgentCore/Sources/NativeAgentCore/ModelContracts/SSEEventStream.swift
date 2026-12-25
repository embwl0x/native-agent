import Foundation
// Blueprint: | `SSEEventStream.swift` | Iterate async server-sent event frames |

public struct SSEEventStream<Chunks: AsyncSequence & Sendable>: AsyncSequence, Sendable
where Chunks.Element == Data {
    public typealias Element = SSEEvent

    private let chunks: Chunks
    private let lifetime: ProviderRequestLifetime

    public init(_ chunks: Chunks, lifetime: ProviderRequestLifetime) {
        self.chunks = chunks
        self.lifetime = lifetime
    }

    public func makeAsyncIterator() -> AsyncIterator {
        lifetime.admitted?()
        return AsyncIterator(chunks: chunks.makeAsyncIterator(), parser: SSEEventParser(onActivity: lifetime.activity))
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        var chunks: Chunks.AsyncIterator
        var parser: SSEEventParser
        var chunk = Data()
        var offset = 0
        var finished = false

        public mutating func next() async throws -> SSEEvent? {
            guard !finished else { return nil }
            while true {
                try Task.checkCancellation()
                if offset == chunk.count {
                    guard let next = try await chunks.next(isolation: #isolation) else {
                        try Task.checkCancellation()
                        finished = true
                        return parser.finishProviderStream()
                    }
                    chunk = next
                    offset = 0
                    try Task.checkCancellation()
                }
                if let event = parser.consume(chunk.span, offset: &offset) {
                    try Task.checkCancellation()
                    return event
                }
            }
        }
    }
}
