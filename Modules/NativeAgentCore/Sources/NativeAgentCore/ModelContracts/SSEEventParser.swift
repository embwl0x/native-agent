import Foundation
// Blueprint: | `SSEEventParser.swift` | Decode server-sent event bytes into frames |

public struct SSEEventParser: Sendable {
    private var payload = Data()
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
        if afterCR, byte == 0x0A {
            afterCR = false
            if bufferedBytes > 0 { bufferedBytes += 1 }
            if bufferedBytes > maximumBytes { throw CocoaError(.fileReadTooLarge) }
            return nil
        }
        afterCR = false
        guard bufferedBytes < maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        bufferedBytes += 1
        guard byte == 0x0A || byte == 0x0D else { lineBytes.append(byte); return nil }
        afterCR = byte == 0x0D
        defer { lineBytes.removeAll(keepingCapacity: true) }
        do { _ = try UTF8Span(validating: lineBytes.span) }
        catch {
            invalidLine = true
            return nil
        }
        if lineBytes.isEmpty {
            guard !invalidLine else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            bufferedBytes = 0
        }
        let line = lineBytes
        return consume(line.span)
    }

    mutating func consume(_ bytes: Span<UInt8>, offset: inout Int) -> SSEEvent? {
        while offset < bytes.count {
            if afterCR {
                afterCR = false
                if bytes[offset] == 10 { offset += 1; continue }
            }
            let start = offset
            while offset < bytes.count, bytes[offset] != 10, bytes[offset] != 13 { offset += 1 }
            let part = bytes.extracting(start..<offset)
            if offset == bytes.count || !lineBytes.isEmpty {
                part.withUnsafeBufferPointer { unsafe lineBytes.append(contentsOf: $0) }
                if offset == bytes.count { return nil }
            }
            afterCR = bytes[offset] == 13
            offset += 1
            if lineBytes.isEmpty {
                if let event = consume(part) { return event }
            } else {
                let line = lineBytes
                defer { lineBytes.removeAll(keepingCapacity: true) }
                if let event = consume(line.span) { return event }
            }
        }
        return nil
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
            payload = Data()
            hasData = false
            eventName = nil
        }
        if hasData || eventName != nil { onActivity?() }
        guard hasData else { return nil }
        let event = SSEEvent(event: eventName, payload: payload)
        ProviderStreamContext.diagnosticEvent?(event)
        return event
    }
}
