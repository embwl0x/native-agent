import Foundation
// Blueprint: | `Happening.swift` | `Happening` and `Thought`: the one form of every change the agent's attention takes in, with a short preview, the content it is heard by, the letters it brought and the admitted queue text |

public struct Happening: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case returned, moment, body, world, `self` }
    public static let wordsLimit = 280
    public static let contentLimit = 2_048
    public static let showsLimit = 4_000

    public struct Letter: Codable, Sendable, Equatable {
        public let id: String
        public let from: String?
        public let who: String
        public let answers: [String]?
        public let link: String?
        public let mail: Mail?
        public let withdrawn: Bool?
        public fileprivate(set) var span: Range<Int>?
        public fileprivate(set) var enriched: Int?

        public struct Mail: Codable, Sendable, Equatable {
            public let row: Int64
            public let header: String?
            public let account: String?

            public init(row: Int64, header: String?, account: String?) {
                self.row = row
                self.header = header
                self.account = account
            }
        }

        public init(id: String, from: String?, who: String, answers: [String] = [], link: String?,
                    mail: Mail? = nil, withdrawn: Bool = false) {
            self.id = Self.named(id); self.from = from.flatMap(Self.address); self.who = who
            self.answers = answers.isEmpty ? nil : answers.map(Self.named); self.link = link
            self.mail = mail
            self.withdrawn = withdrawn ? true : nil
        }

        public static func named(_ id: String) -> String { id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n")) }

        public static func address(_ text: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let at = text.lastIndex(of: "@") {
                guard at > text.startIndex, text[at...].contains("."), !text.contains(where: \.isWhitespace) else { return nil }
                return text.lowercased()
            }
            let digits = text.filter(\.isNumber)
            guard (7...15).contains(digits.count), text.allSatisfy({ $0.isNumber || "+()-. ".contains($0) }) else { return nil }
            return "+" + digits
        }

        public func isFrom(_ person: String) -> Bool {
            guard let from, let person = Self.address(person) else { return false }
            guard from.hasPrefix("+"), person.hasPrefix("+"), min(from.count, person.count) > 10 else { return from == person }
            return from.suffix(10) == person.suffix(10)
        }
    }

    public var kind: Kind
    public var subject: String
    public var door: String
    public var who: String
    public var words: String
    public var content: String?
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
    public var whose: [String]?
    public var shows: String?
    public private(set) var showsDigest: String?
    public var watch: String?
    public var settled: Bool?
    public var matures: String?
    public var cause: String?
    public var ownWork: Bool?
    public private(set) var letters: [Letter]?

    public init(_ kind: Kind, subject: String, door: String, who: String = "world", words: String, content: String? = nil, once: String,
                signal: String? = nil, care: String? = nil, moved: Double? = nil, open: Bool? = nil,
                route: String? = nil, reply: String? = nil, peers: [String]? = nil, elevated: [String]? = nil,
                whose: [String]? = nil, shows: String? = nil, watch: String? = nil, settled: Bool? = nil, matures: String? = nil, cause: String? = nil,
                taskRange: Range<Int>? = nil, taskAccess: ICloudChatFileAccessPolicy.Ceiling? = nil) {
        self.kind = kind; self.subject = subject; self.door = door; self.who = who
        let preview = words.prefix(Self.wordsLimit)
        self.words = String(preview); self.once = once; self.signal = signal
        if let taskRange, kind == .moment {
            self.taskRange = taskRange
            if preview.endIndex != words.endIndex { taskTail = String(words[preview.endIndex...]) }
        }
        self.taskAccess = taskAccess
        if kind == .world, let whole = content ?? (preview.endIndex != words.endIndex ? words : nil), !whole.isEmpty {
            self.content = String(whole.prefix(Self.contentLimit))
        }
        self.care = care; self.moved = moved.flatMap { $0.isFinite ? $0 : nil }; self.open = open; self.route = route; self.reply = reply
        self.peers = peers.flatMap { $0.isEmpty ? nil : $0 }; self.elevated = elevated.flatMap { $0.isEmpty ? nil : $0 }
        self.whose = whose
        let excerpt = shows.map { String($0.prefix(Self.showsLimit)) }
        self.shows = excerpt
        self.showsDigest = kind == .returned && excerpt?.count == Self.showsLimit ? shows.map(SHA256Hex.of(utf8:)) : nil
        self.watch = watch
        self.settled = settled == true ? true : nil
        self.matures = matures
        self.cause = cause
    }

    public var heard: String { content ?? words }

    public var brought: [String] {
        if let whose { return whose }
        guard bringsWords else { return [] }
        let named = door.split(separator: ":").map(String.init)
        return [kind == .world ? named.joined(separator: " ") : named.first ?? door]
    }

    public var bringsWords: Bool {
        signal == nil && (kind == .world ? content != nil : kind == .returned && !subject.hasPrefix(Self.retoldPrefix))
    }

    public var canAnswer: Bool { letters?.contains { $0.withdrawn != true } ?? true }

    public var summaries: Int { letters?.count(where: { $0.enriched != nil }) ?? 0 }

    public func passage(_ index: Int) -> String? {
        guard let letters, letters.indices.contains(index) else { return nil }
        guard let span = letters[index].span else { return letters.count == 1 ? heard : nil }
        guard span.lowerBound >= 0, span.upperBound <= heard.count else { return nil }
        return String(heard.dropFirst(span.lowerBound).prefix(span.count))
    }

    public mutating func setLetters(_ parts: [(Letter, String)]) {
        var joined = "", sources: [Letter] = []
        for (var letter, text) in parts {
            if !sources.isEmpty { joined += "\n" }
            let start = joined.count
            joined += text
            letter.span = start..<joined.count
            sources.append(letter)
        }
        letters = sources
        content = joined
        let prefix = sources.count > 1 ? "\(sources.count) \(door == "mail" ? "emails" : "messages"). " : ""
        words = String((prefix + sources.indices.compactMap { passage($0) }.joined(separator: " | ")).prefix(Self.wordsLimit))
    }

    public mutating func addSummary(_ text: String, at index: Int) -> Bool {
        guard var letters, letters.indices.contains(index), letters[index].mail != nil,
              letters[index].enriched == nil, !text.isEmpty, heard.count + text.count < Self.contentLimit else { return false }
        let passages = letters.indices.compactMap { passage($0) }
        guard passages.count == letters.count else { return false }
        letters[index].enriched = summaries + 1
        setLetters(letters.indices.map { (letters[$0], passages[$0] + ($0 == index ? "\n" + text : "")) })
        return true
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
    public var isHour: Bool { door == Self.hourDoor }
    public var id: String { Self.id(once: once) }
    public static let dreamDoor = "dream"
    public static let hourDoor = "sense:hour"
    public static let retoldPrefix = "return:"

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
        public var isKnown: Bool { isEvidence || self == .withheld }
    }

    public var node: String?
    public var drive: Double?
    public var happenings: [String]
    public var through: [String]
    public var contributingDoors: [String]?
    public var quietEvidence: String?
    public var kind: String
    public var session: String
    public var run: String?

    public init(node: String?, drive: Double?, happenings: [String], through: [String], kind: String, session: String, run: String?) {
        self.node = node; self.drive = drive; self.happenings = happenings; self.through = through
        self.kind = kind; self.session = session; self.run = run
    }

    public var isHour: Bool { through.contains(Happening.hourDoor) }
}
