import Darwin
import Foundation
import PersistenceCore

// Blueprint: | `TelegramOffsetCursor.swift` | `TelegramOffsetCursor`: monotonic; only missing state bootstraps |

public struct TelegramOffsetCursor: Sendable {
    public static let maximumPayloadBytes = 4 * 1024

    public let fileURL: URL

    public init(
        fileURL: URL
    ) {
        self.fileURL = fileURL
    }

    public func load() throws -> Int {
        try savedOffset() ?? 0
    }

    private func savedOffset() throws -> Int? {
        var info = stat()
        if unsafe lstat(fileURL.path, &info) != 0 {
            let code = errno
            if code == ENOENT { return nil }
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            throw TelegramOffsetCursorError.unreadable(error.localizedDescription)
        }

        let values: URLResourceValues
        do {
            values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        } catch {
            throw TelegramOffsetCursorError.unreadable(error.localizedDescription)
        }
        if let size = values.fileSize, size > Self.maximumPayloadBytes {
            throw TelegramOffsetCursorError.oversized(actualBytes: size, maximumBytes: Self.maximumPayloadBytes)
        }

        let payload: Data
        do {
            payload = try Data(contentsOf: fileURL)
        } catch {
            throw TelegramOffsetCursorError.unreadable(error.localizedDescription)
        }
        let decoded: JSONValue
        do {
            decoded = try JSONValue.parse(payload)
        } catch {
            throw TelegramOffsetCursorError.malformed
        }
        return try Self.offset(from: decoded)
    }

    @discardableResult
    public func advance(to requestedOffset: Int) async throws -> Int {
        guard requestedOffset >= 0 else {
            throw TelegramOffsetCursorError.invalidOffset
        }
        let cursor = self
        return try await DurableFiles.withFileLock(fileURL) {
            let current = try cursor.savedOffset()
            let next = max(current ?? 0, requestedOffset)
            if current != next {
                try await DurableFiles.writeJSON(
                    .object(["offset": .int(Int64(next))]),
                    to: cursor.fileURL
                )
            }
            return next
        }
    }

    private static func offset(from value: JSONValue) throws -> Int {
        guard case .object(let object) = value,
              let rawOffset = object["offset"] else {
            throw TelegramOffsetCursorError.malformed
        }

        switch rawOffset {
        case .int(let value):
            guard value >= 0, value <= Int64(Int.max) else {
                throw TelegramOffsetCursorError.invalidOffset
            }
            return Int(value)
        case .double(let value):
            guard value.isFinite,
                  value >= 0,
                  value.rounded(.towardZero) == value,
                  let offset = Int(exactly: value) else {
                throw TelegramOffsetCursorError.invalidOffset
            }
            return offset
        default:
            throw TelegramOffsetCursorError.invalidOffset
        }
    }
}

public enum TelegramOffsetCursorError: Error, Sendable, Equatable, LocalizedError {
    case unreadable(String)
    case oversized(actualBytes: Int, maximumBytes: Int)
    case malformed
    case invalidOffset

    public var errorDescription: String? {
        switch self {
        case .unreadable(let detail):
            return """
                telegram_cursor_unreadable: \(detail). Restore read access to this bot's last_offset.json; do not reset it to zero, \
                which can replay actions.
                """
        case .oversized(let actualBytes, let maximumBytes):
            return """
                telegram_cursor_oversized: Cursor is \(actualBytes) bytes; limit \(maximumBytes). Repair this bot's \
                last_offset.json with its confirmed offset; resetting to zero can replay actions.
                """
        case .malformed:
            return """
                telegram_cursor_malformed: Cursor is malformed. Repair this bot's last_offset.json as {\"offset\":N} using its \
                confirmed offset; resetting to zero can replay actions.
                """
        case .invalidOffset:
            return """
                telegram_cursor_invalid: Offset must be a nonnegative whole number. Repair this bot's last_offset.json using its \
                confirmed offset; resetting to zero can replay actions.
                """
        }
    }
}
