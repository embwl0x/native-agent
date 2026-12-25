import Foundation
// Blueprint: | `ConversationAsk.swift` | The one question a window asks about a conversation: the stretches of it the window holds, each by its first and last row and how much more is wanted at either end, the place it reaches for, and what it holds by last answer or by digest. An answer gives the order or edits to it, the changed rows and the gaps |

public struct ConversationAsk: Codable, Sendable, Equatable {
    public enum Place: Codable, Sendable, Equatable {
        case message(String)
        case row(Int)

        public func isAmong(_ stretches: [ConversationAnswer.Stretch], writing: String?) -> Bool {
            switch self {
            case .message(let message): return message == writing || stretches.contains { $0.order.contains(message) }
            case .row(let row):
                var start = 0
                for stretch in stretches {
                    start += stretch.apart
                    guard row >= start else { return false }
                    start += stretch.order.count
                    if row < start { return true }
                }
                return !stretches.isEmpty
            }
        }
    }

    public struct Stretch: Codable, Sendable, Equatable {
        public var from: String
        public var through: String?
        public var before: Int
        public var after: Int

        public init(from: String, through: String?, before: Int = 0, after: Int = 0) {
            (self.from, self.through, self.before, self.after) = (from, through, before, after)
        }
    }

    public var session: String
    public var stretches: [Stretch]
    public var reaching: Place?
    public var base: ConversationAnswer.Base?
    public var holding: [String: String]

    public init(session: String, stretches: [Stretch], reaching: Place?, holding: [String: String], base: ConversationAnswer.Base? = nil) {
        self.base = base
        (self.session, self.stretches, self.reaching, self.holding) = (session, stretches, reaching, holding)
    }

    public var tail: Stretch? { stretches.last { $0.through == nil } }
    public var away: [Stretch] { stretches.filter { $0.through != nil } }
    public var reachesAway: Bool { reaching != nil || !away.isEmpty }
}

public struct ConversationAnswer: Codable, Sendable, Equatable {
    public struct Stretch: Codable, Sendable, Equatable {
        public var apart: Int
        public var order: [String]

        public init(apart: Int, order: [String]) { (self.apart, self.order) = (apart, order) }
    }

    public struct Base: Codable, Sendable, Equatable {
        public let revision: ConversationRevision
        public let id: UUID
    }

    public struct Span: Codable, Sendable, Equatable {
        public let apart: Int
        public let count: Int

        public init(_ stretch: Stretch) { (apart, count) = (stretch.apart, stretch.order.count) }
    }

    public struct Changes: Codable, Sendable, Equatable {
        public let from: Base
        public var removed: [Range<Int>] = []
        public var inserted: [Range<Int>] = []
        public var replaced: [Int] = []
        public var spans: [Span]?
        public var aboveChanged = false

        public init(from: Base) { self.from = from }
    }

    public var session: String
    public var revision: ConversationRevision
    public var id = UUID()
    public var base: Base { Base(revision: revision, id: id) }
    public var changes: Changes?
    public var stretches: [Stretch]
    public var rows: [HeldRow]
    public var above: [TranscriptQuietLine]
    public var missing: Bool

    public init(session: String, revision: ConversationRevision, stretches: [Stretch], rows: [HeldRow],
                above: [TranscriptQuietLine] = [], missing: Bool = false) {
        (self.session, self.revision, self.stretches, self.rows) = (session, revision, stretches, rows)
        (self.above, self.missing) = (above, missing)
    }
}

public struct ConversationRevision: Codable, Sendable, Hashable {
    public var life: UUID
    public var count: UInt64

    public init(life: UUID, count: UInt64) { (self.life, self.count) = (life, count) }
}
