import Foundation
// Blueprint: | `TranscriptRowFace.swift` | Mac-owned presentation of one row, everything drawn beside it included, carried to whoever shows it |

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

    public struct Trouble: Codable, Hashable, Sendable {
        public var words: String
        public var retries: Bool
        public init(words: String, retries: Bool) { (self.words, self.retries) = (words, retries) }
    }

    public var seat: Seat
    public var words: String?
    public var tag: Tag?
    public var label: String?
    public var quiet: Bool?
    public var line: String?
    public var asks: Bool?
    public var changes: [TranscriptChange]?
    public var alone: Bool?
    public var cards: [String]?
    public var open: [OpenWords]?
    public var answers: InHand?
    public var under: [TranscriptQuietLine]?
    public var trouble: Trouble?

    public init(seat: Seat, words: String? = nil, tag: Tag? = nil, label: String? = nil, quiet: Bool? = nil, line: String? = nil,
                asks: Bool? = nil, changes: [TranscriptChange]? = nil) {
        (self.seat, self.words, self.tag, self.label, self.quiet, self.line) = (seat, words, tag, label, quiet, line)
        (self.asks, self.changes) = (asks, changes)
    }

    public static func plain(_ row: some TranscriptRow) -> Self {
        Self(seat: row.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user" ? .right : .left)
    }
}
