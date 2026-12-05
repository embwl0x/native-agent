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

    /// Providers read only a status-validated 2xx body as SSE, so starting to read one is the provider's admission of the request.
    public func makeAsyncIterator() -> AsyncIterator {
        lifetime.admitted?()
        return AsyncIterator(bytes: bytes.makeAsyncIterator(), parser: SSEEventParser(onActivity: lifetime.activity))
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: Bytes.AsyncIterator
        var parser: SSEEventParser
        var finished = false
        var lineBuf: [UInt8] = []

        public mutating func next() async throws -> SSEEvent? {
            guard !finished else { return nil }
            while let byte = try await bytes.next(isolation: #isolation) {
                guard byte == 0x0A else {
                    lineBuf.append(byte)
                    continue
                }
                let event = parser.consume(lineBuf.span)
                lineBuf.removeAll(keepingCapacity: true)
                if let event { return event }
            }
            finished = true
            defer { lineBuf = [] }
            // A final unterminated line still contributes data.
            if !lineBuf.isEmpty, let event = parser.consume(lineBuf.span) {
                return event
            }
            // Providers may close before the final blank event delimiter.
            return parser.flush()
        }
    }
}
