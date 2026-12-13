import Foundation
// Blueprint: | `FeedPolicy.swift` | `JSONLLineCaps`, `JSONLPathOwnedCapPolicy`; Path-owned retention budgets. |

public enum JSONLLineCaps {
    public static let activityEvents = 5000
    public static let activityTrimTargetLines = 4000
    public static let activityMinimumRowsPerKind = 8
    public static let traceMaximumBytes = 8 * 1024 * 1024

    public static let actionReceipts = 5000
    public static let slackReceipts = 5000
    public static let telegramReceipts = 5000
    public static let receiptTrimTargetLines = 4000
    public static let telegramBlocked = 5000

    public static let studioJournal = 100_000

    public static let studioCanon = 20_000

    public static let capCheckStride = 128
}

public struct JSONLPathOwnedCapPolicy: Sendable, Equatable {
    public var minimumRowsPerKind: Int?
    public var maxLines: Int
    public var lineCheckStride: Int
    public var trimToLines: Int?
    public var maxBytes: Int?
    public var trimToBytes: Int?

    public init(
        maxLines: Int,
        minimumRowsPerKind: Int? = nil,
        lineCheckStride: Int = 1,
        trimToLines: Int? = nil,
        maxBytes: Int? = nil,
        trimToBytes: Int? = nil
    ) {
        self.minimumRowsPerKind = minimumRowsPerKind
        self.maxLines = maxLines
        self.lineCheckStride = lineCheckStride
        self.trimToLines = trimToLines
        self.maxBytes = maxBytes
        self.trimToBytes = trimToBytes
    }
}

public func jsonlPathOwnedCapPolicy(for path: URL) -> JSONLPathOwnedCapPolicy? {
    let file = path.lastPathComponent
    let parent = path.deletingLastPathComponent().lastPathComponent
    if file == "receipts.jsonl", ["browser", "actions"].contains(parent),
       path.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "native_power" {
        return JSONLPathOwnedCapPolicy(maxLines: JSONLLineCaps.actionReceipts)
    }
    if file == "receipts.jsonl", parent == "telegram" {
        return JSONLPathOwnedCapPolicy(
            maxLines: JSONLLineCaps.telegramReceipts,
            lineCheckStride: JSONLLineCaps.capCheckStride,
            trimToLines: JSONLLineCaps.receiptTrimTargetLines
        )
    }
    if file == "events.jsonl", parent == "activity" {
        return JSONLPathOwnedCapPolicy(
            maxLines: JSONLLineCaps.activityEvents,
            minimumRowsPerKind: JSONLLineCaps.activityMinimumRowsPerKind,
            lineCheckStride: JSONLLineCaps.capCheckStride,
            trimToLines: JSONLLineCaps.activityTrimTargetLines
        )
    }
    if file == "journal.jsonl",
       parent == "journal",
       path.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "studio" {
        return JSONLPathOwnedCapPolicy(maxLines: JSONLLineCaps.studioJournal)
    }
    if file == "canon.jsonl",
       parent == "canon",
       path.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "studio" {
        return JSONLPathOwnedCapPolicy(maxLines: JSONLLineCaps.studioCanon)
    }
    return nil
}
