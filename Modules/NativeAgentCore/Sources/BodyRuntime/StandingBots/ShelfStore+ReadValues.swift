import Foundation
// Blueprint: | `ShelfStore+ReadValues.swift` | Shelf read pages, cursors and index rows. |

public struct ShelfIndexRow: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let botId: UUID
    public let briefVersion: Int
    public let runAt: Date
    public let coverageStart: Date
    public let coverageEnd: Date
    public let headline: String
    public let headlineTruncated: Bool
    public let runHealth: ShelfRunHealth
}

public struct ShelfReadPage: Equatable, Sendable {
    let entries: [ShelfEntry]
    let approvalDecisions: [ShelfEntry]
    public let rows: [ShelfIndexRow]
    public let nextCursor: String?
    public let truncated: Bool
    public var nextOffset: Int? = nil

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rows == rhs.rows && lhs.nextCursor == rhs.nextCursor && lhs.truncated == rhs.truncated && lhs.nextOffset == rhs.nextOffset
    }
}

/// Sparse acknowledgements deliberately preserve holes: reading a later book cannot hide an earlier one.
public struct ShelfReaderCursor: Codable, Equatable, Sendable {
    public let readerId: String
    public internal(set) var readEntryIds: Set<UUID>
}
