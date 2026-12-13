import Foundation
// Blueprint: | `SSEEventParser.swift` | Decode server-sent event bytes into frames |

public struct SSEEventParser: Sendable {
    private var payload: [UInt8] = []
    private var hasData = false
    private var eventName: String?
    private let onActivity: (@Sendable () -> Void)?
    private var lineBytes: [UInt8] = []
    private var afterCR = false
    private var bufferedBytes = 0
    private var invalidLine = false

    public init(onActivity: (@Sendable () -> Void)? = nil) {
        self.onActivity = onActivity
    }

    public mutating func consume(byte: UInt8, maximumBytes: Int) throws -> SSEEvent? {
        try consume(byte: byte, peerLimit: maximumBytes)
    }

    mutating func consume(byte: UInt8, peerLimit: Int? = nil) throws -> SSEEvent? {
        if afterCR, byte == 0x0A {
            afterCR = false
            if bufferedBytes > 0 { bufferedBytes += 1 }
            if let peerLimit, bufferedBytes > peerLimit { throw CocoaError(.fileReadTooLarge) }
            return nil
        }
        afterCR = false
        if let peerLimit {
            guard bufferedBytes < peerLimit else { throw CocoaError(.fileReadTooLarge) }
            bufferedBytes += 1
        }
        guard byte == 0x0A || byte == 0x0D else { lineBytes.append(byte); return nil }
        afterCR = byte == 0x0D
        defer { lineBytes.removeAll(keepingCapacity: true) }
        if peerLimit != nil {
            do { _ = try UTF8Span(validating: lineBytes.span) }
            catch {
                invalidLine = true
                return nil
            }
        }
        if lineBytes.isEmpty {
            guard !invalidLine else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            bufferedBytes = 0
        }
        let line = lineBytes
        return consume(line.span)
    }

    mutating func finishProviderStream() -> SSEEvent? {
        if !lineBytes.isEmpty {
            let line = lineBytes
            lineBytes = []
            _ = consume(line.span)
        }
        return flush()
    }

    private mutating func consume(_ line: Span<UInt8>) -> SSEEvent? {
        let end = line.count
        guard end > 0 else { return flush() }
        if line[0] == 58 {
            onActivity?()
            return nil
        }
        var colon = 0
        while colon < end, line[colon] != 58 { colon += 1 }
        var start = min(colon + 1, end)
        if start < end, line[start] == 32 { start += 1 }
        let value = line.extracting(start..<end)
        let field = line.extracting(0..<colon)
        if field.withUnsafeBufferPointer({ unsafe $0.elementsEqual("data".utf8) }) {
            if hasData { payload.append(10) }
            hasData = true
            value.withUnsafeBufferPointer { unsafe payload.append(contentsOf: $0) }
        } else if field.withUnsafeBufferPointer({ unsafe $0.elementsEqual("event".utf8) }) {
            eventName = value.withUnsafeBufferPointer { unsafe String(decoding: $0, as: UTF8.self) }
        }
        return nil
    }

    public mutating func flush() -> SSEEvent? {
        defer {
            payload.removeAll(keepingCapacity: true)
            hasData = false
            eventName = nil
        }
        if hasData || eventName != nil { onActivity?() }
        guard hasData else { return nil }
        let event = SSEEvent(event: eventName, data: String(decoding: payload, as: UTF8.self))
        ProviderStreamContext.diagnosticEvent?(event)
        return event
    }
}
