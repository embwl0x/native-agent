import Foundation
// Blueprint: | `Happening.swift` | `Happening` and `Thought`: the one form of every change the agent's attention takes in, with a short preview and the admitted queue text |

public struct Happening: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case returned, moment, body, world, `self` }
    public static let wordsLimit = 280
    public static let showsLimit = 4_000

    public var kind: Kind
    public var subject: String
    public var door: String
    public var who: String
    public var words: String
    public private(set) var taskRange: Range<Int>?
    private var taskTail: String?
    public var taskAccess: ICloudChatFileAccessPolicy.Ceiling?
    public var once: String
    public var signal: String?
    public var care: String?
    public var moved: Double?
    public var open: Bool?
    public var route: String?
    public var reply: String?
    public var peers: [String]?
    public var elevated: [String]?
    public var shows: String?
    public private(set) var showsDigest: String?
    public var watch: String?
    public var settled: Bool?
    public var matures: String?

    public init(_ kind: Kind, subject: String, door: String, who: String = "world", words: String, once: String,
                signal: String? = nil, care: String? = nil, moved: Double? = nil, open: Bool? = nil,
                route: String? = nil, reply: String? = nil, peers: [String]? = nil, elevated: [String]? = nil,
                shows: String? = nil, watch: String? = nil, settled: Bool? = nil, matures: String? = nil,
                taskRange: Range<Int>? = nil, taskAccess: ICloudChatFileAccessPolicy.Ceiling? = nil) {
        self.kind = kind; self.subject = subject; self.door = door; self.who = who
        self.words = String(words.prefix(Self.wordsLimit)); self.once = once; self.signal = signal
        if let taskRange, kind == .moment {
            self.taskRange = taskRange
            let tail = words.dropFirst(Self.wordsLimit)
            if !tail.isEmpty { taskTail = String(tail) }
            self.taskAccess = taskAccess
        }
        self.care = care; self.moved = moved.flatMap { $0.isFinite ? $0 : nil }; self.open = open; self.route = route; self.reply = reply
        self.peers = peers.flatMap { $0.isEmpty ? nil : $0 }; self.elevated = elevated.flatMap { $0.isEmpty ? nil : $0 }
        let excerpt = shows.map { String($0.prefix(Self.showsLimit)) }
        self.shows = excerpt
        self.showsDigest = kind == .returned && excerpt?.count == Self.showsLimit ? shows.map(SHA256Hex.of(utf8:)) : nil
        self.watch = watch
        self.settled = settled == true ? true : nil
        self.matures = matures
    }

    public var admittedWords: String { taskTail.map { words + $0 } ?? words }

    public var taskWords: String {
        guard let taskRange else { return words }
        let words = admittedWords
        let visible = taskRange.clamped(to: 0..<words.count)
        return String(words.dropFirst(visible.lowerBound).prefix(visible.count))
    }

    public var watchNews: Bool { kind == .world && door.hasPrefix("sense:") && subject.hasPrefix(door + ":") }
    public var owed: Bool { kind != .world && kind != .self && settled != true }
    public var isDream: Bool { door == Self.dreamDoor }
    public var id: String { Self.id(once: once) }
    public static let dreamDoor = "dream"

    public static func id(once: String) -> String { "happening:" + once }

    public static func causalIDBounds(oncePrefix: String) -> (lowerBound: String, upperBound: String) {
        precondition(oncePrefix.last == ":", "A causal once prefix must end in ':'.")
        let lowerBound = id(once: oncePrefix)
        return (lowerBound, String(lowerBound.dropLast()) + ";")
    }

    public var destination: String { "conversation:" + (route ?? Self.stream) }
    public static let stream = "mind"
}

public struct Thought: Codable, Sendable, Equatable {
    public enum Outcome: String, CaseIterable, Sendable {
        case hit, empty, withheld, failed
        public var hadEffect: Bool { self == .hit }
        public var isEvidence: Bool { hadEffect || self == .empty }
        public var settlesReadRepair: Bool { isEvidence || self == .withheld }
    }

    public var node: String?
    public var drive: Double?
    public var happenings: [String]
    public var through: [String]
    public var contributingDoors: [String]?
    public var kind: String
    public var session: String
    public var run: String?

    public init(node: String?, drive: Double?, happenings: [String], through: [String], kind: String, session: String, run: String?) {
        self.node = node; self.drive = drive; self.happenings = happenings; self.through = through
        self.kind = kind; self.session = session; self.run = run
    }

    public static let careMoved = "care.moved"

    public static func movedCare(_ claims: [Experience.Claim]) -> Bool {
        claims.contains { $0.claim == careMoved && !$0.evidence.isEmpty }
    }
}
