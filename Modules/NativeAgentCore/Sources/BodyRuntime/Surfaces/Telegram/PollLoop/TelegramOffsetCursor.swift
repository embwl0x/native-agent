import Foundation
import PersistenceCore

// Blueprint: | `TelegramOffsetCursor.swift` | `TelegramOffsetCursor`: monotonic; only missing state bootstraps |

public struct TelegramOffsetCursor: Sendable {
    private let saved: Kept<Int?>

    public init(fileURL: URL) {
        saved = .at(fileURL, empty: nil, form: KeptForm(
            encode: { try JSONValue.object(["offset": .int(Int64($0 ?? 0))]).serializedData(pretty: true) },
            decode: {
                guard let value = try? JSONValue.parse($0) else { throw TelegramOffsetCursorError.malformed }
                return try Self.offset(from: value)
            }))
    }

    public func load() throws -> Int {
        try naming { try saved.read() ?? 0 }
    }

    @discardableResult
    public func advance(to requestedOffset: Int) throws -> Int {
        guard requestedOffset >= 0 else { throw TelegramOffsetCursorError.invalidOffset }
        return try naming {
            try saved.edit { offset in
                let next = max(offset ?? 0, requestedOffset)
                offset = next
                return next
            }
        }
    }

    private func naming(_ work: () throws -> Int) throws -> Int {
        do { return try work() }
        catch let error as TelegramOffsetCursorError { throw error }
        catch { throw TelegramOffsetCursorError.unreadable(error.localizedDescription) }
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
    case malformed
    case invalidOffset

    public var errorDescription: String? {
        switch self {
        case .unreadable(let detail):
            return """
                telegram_cursor_unreadable: \(detail). Restore read access to this bot's last_offset.json; do not reset it to zero, \
                which can replay actions.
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
