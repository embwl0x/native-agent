import Foundation
// Blueprint: | `TranscriptRowFace.swift` | Mac-owned transcript presentation carried to the phone |

/// Mac-owned transcript presentation, carried to the phone with its row. Local rows use `plain` until the Mac reads them.
public struct TranscriptRowFace: Codable, Hashable, Sendable {
    public enum Seat: String, Codable, Sendable {
        case right, left, envelope
    }

    public struct Tag: Codable, Hashable, Sendable {
        public var symbol: String
        public var label: String
        public var automated: Bool
        public init(symbol: String, label: String, automated: Bool) {
            (self.symbol, self.label, self.automated) = (symbol, label, automated)
        }
    }

    public var seat: Seat
    public var words: String?
    public var tag: Tag?
    public var label: String?
    public var quiet: Bool?
    public var line: String?
    public var failed: Bool?
    public var receipt: String?
    /// A decision still owed on this row: it draws its approval and never folds.
    public var asks: Bool?
    public var headline: String?
    public var detail: String?

    public init(seat: Seat, words: String? = nil, tag: Tag? = nil, label: String? = nil, quiet: Bool? = nil, line: String? = nil,
                failed: Bool? = nil, receipt: String? = nil, asks: Bool? = nil, headline: String? = nil, detail: String? = nil) {
        (self.seat, self.words, self.tag, self.label, self.quiet, self.line) = (seat, words, tag, label, quiet, line)
        (self.failed, self.receipt, self.asks, self.headline, self.detail) = (failed, receipt, asks, headline, detail)
    }

    public static func plain(_ row: some TranscriptRow) -> Self {
        Self(seat: row.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user" ? .right : .left)
    }
}
