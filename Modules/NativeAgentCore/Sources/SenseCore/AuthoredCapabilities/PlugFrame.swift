import Foundation
import PersistenceCore
// Blueprint: | `PlugFrame.swift` | Length-prefixed framing codec and payload bounds for the program host |

public struct PlugFrame: Sendable {
    public static let limit = 24 * 1024 * 1024
    public let header: Data
    public let flags: UInt8
    public let payload: Data

    public init(header: Data, flags: UInt8 = 0, payload: Data = Data()) {
        self.header = header
        self.flags = flags
        self.payload = payload
    }

    public init(header: JSONValue, flags: UInt8 = 0, payload: Data = Data()) throws {
        self.init(header: try Self.json(header), flags: flags, payload: payload)
    }

    public static func json(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private static func validate(_ flags: UInt8, _ header: Int, _ payload: Int) throws(SenseFailure) {
        guard flags <= 2, header > 0, header + payload <= limit, flags != 0 || payload == 0 else {
            throw SenseFailure(code: "bad_frame", message: "Invalid plug frame flags or length.")
        }
    }

    public func encoded() throws(SenseFailure) -> Data {
        try Self.validate(flags, header.count, payload.count)
        var bytes = Data([1, flags])
        for length in [header.count, payload.count] {
            var word = UInt32(length).bigEndian
            withUnsafeBytes(of: &word) { unsafe bytes.append(contentsOf: $0) }
        }
        bytes.append(header)
        bytes.append(payload)
        return bytes
    }

    public static func lengths(_ buffer: Data) throws(SenseFailure) -> (UInt8, Int, Int) {
        guard buffer.count >= 10 else { throw SenseFailure(code: "bad_frame", message: "Truncated frame prefix.") }
        let start = buffer.startIndex
        guard buffer[start] == 1 else { throw SenseFailure(code: "bad_frame", message: "Unknown plug version.") }
        func length(_ offset: Int) -> Int {
            buffer[(start + offset)..<(start + offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        let flags = buffer[start + 1], head = length(2), payload = length(6)
        try validate(flags, head, payload)
        return (flags, head, payload)
    }

    public static func take(from buffer: inout Data) throws(SenseFailure) -> PlugFrame? {
        guard buffer.count >= 10 else { return nil }
        let start = buffer.startIndex
        let (flags, head, payload) = try lengths(buffer)
        let middle = start + 10 + head, end = middle + payload
        guard buffer.endIndex >= end else { return nil }
        let frame = PlugFrame(header: buffer.subdata(in: start + 10..<middle), flags: flags,
                              payload: buffer.subdata(in: middle..<end))
        buffer.removeSubrange(start..<end)
        return frame
    }
}
