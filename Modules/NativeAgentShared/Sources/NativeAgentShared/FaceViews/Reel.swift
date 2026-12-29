import Foundation
// Blueprint: | `Reel.swift` | `Reel`: a film kept as a `.reel` Make piece, one more document of elements: places one behind the other, each with its words, its seconds and the piece that is its take, and sounds under them with the second they start at; what is wrong with one, which place a moment is in, and the changes a hand makes to one |

public struct Reel: Sendable, Equatable {
    public static let type = BoardDocument.reelType
    public static let leavesAs = LeavingFormat.mp4.rawValue
    public static let partTypes = ["place", "sound"]
    public static let usualSeconds = 4.0
    public static let longestPart = 3_600.0
    static let ticks = 600.0

    public struct Take: Sendable, Hashable {
        public let ref: String
        public let version: Int?

        public init?(_ said: String) {
            let words = said.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let parts = (words.hasPrefix("piece:") ? String(words.dropFirst(6)) : words).split(separator: "@", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let ref = parts.first, !ref.isEmpty,
                  ref.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
            if parts.count == 2 {
                guard let version = Int(parts[1]), version > 0 else { return nil }
                self.version = version
            } else { version = nil }
            self.ref = String(ref)
        }

        public var address: String { "piece:" + ref + (version.map { "@\($0)" } ?? "") }
    }

    public struct Place: Sendable, Equatable, Identifiable {
        public let id: String
        public let words: String
        public let take: Take?
        public let begins: Double
        public let level: Double
        public let at: Double
        public let seconds: Double
        public var end: Double { at + seconds }
    }

    public struct Sound: Sendable, Equatable, Identifiable {
        public let id: String
        public let words: String
        public let take: Take?
        public let begins: Double
        public let level: Double
        public let at: Double
        public let seconds: Double?
    }

    public var document: BoardDocument

    public init(_ document: BoardDocument) { self.document = document }

    public init(_ text: String) throws {
        document = try BoardDocument(text)
        if let fault { throw BoardDocument.Unreadable(message: fault) }
    }

    public var title: String? { document.fields["title"]?.stringValue }

    public var places: [Place] {
        var at = 0.0
        return document.elements.filter { $0.type == "place" }.map { element in
            let seconds = Self.ticked(element.number("seconds") ?? Self.usualSeconds)
            defer { at += seconds }
            return Place(id: element.id, words: element.string("text") ?? "", take: element.string("piece").flatMap(Take.init),
                         begins: element.number("in") ?? 0, level: element.number("level") ?? 1, at: at, seconds: seconds)
        }
    }

    public var sounds: [Sound] {
        document.elements.filter { $0.type == "sound" }.map { element in
            Sound(id: element.id, words: element.string("text") ?? "", take: element.string("piece").flatMap(Take.init),
                  begins: element.number("in") ?? 0, level: element.number("level") ?? 1, at: Self.ticked(element.number("at") ?? 0),
                  seconds: element.number("seconds").map(Self.ticked))
        }
    }

    public var seconds: Double { places.last?.end ?? 0 }
    public var takes: [Take] { Self.takes(places, sounds) }

    static func takes(_ places: [Place], _ sounds: [Sound]) -> [Take] {
        var seen = Set<Take>()
        return (places.compactMap(\.take) + sounds.compactMap(\.take)).filter { seen.insert($0).inserted }
    }

    public func place(at moment: Double) -> Place? { Self.place(at: moment, in: places) }

    static func place(at moment: Double, in places: [Place]) -> Place? {
        return places.first { moment >= $0.at && moment < $0.end } ?? places.last.flatMap { moment >= $0.at ? $0 : nil }
    }

    public static func clock(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded()), left = tenths % 10
        return unsafe String(format: "%d:%02d", tenths / 600, tenths / 10 % 60) + (left == 0 ? "" : ".\(left)")
    }

    public static func length(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    private static func ticked(_ seconds: Double) -> Double { (seconds * ticks).rounded() / ticks }

    public static func fault(of element: BoardDocument.Element) -> String? {
        let called = element.id.isEmpty ? "a " + element.type : element.type + " " + element.id
        guard partTypes.contains(element.type) else { return "\(called) does not belong in a film: it holds places and sounds." }
        let limits: [(key: String, range: ClosedRange<Double>, meant: String)] = [("seconds", 0.1...longestPart, "from 0.1 to 3600"),
            ("in", 0...86_400, "0 or more"), ("at", 0...86_400, "0 or more"), ("level", 0...1, "from 0 to 1")]
        for (key, range, meant) in limits {
            guard let given = element.fields[key], given != .null else { continue }
            guard let number = given.doubleValue, range.contains(number) else { return "\(key) of \(called) is a number \(meant)." }
        }
        if element.type == "place", element.fields["at"] != nil { return "\(called) has no at: places follow one another in their order." }
        if let piece = element.fields["piece"], piece != .null, piece.stringValue.flatMap(Take.init) == nil {
            return "piece of \(called) names a piece in Make, <ref> or <ref>@<version>."
        }
        if element.type == "sound", element.string("piece") == nil { return "\(called) names the piece it plays: piece:\"<ref>\"." }
        if element.type == "place", element.string("piece") == nil,
           element.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            return "\(called) needs its words in text, or the piece it shows."
        }
        return nil
    }

    public var fault: String? {
        document.elements.lazy.compactMap(Self.fault).first
    }

    @discardableResult public mutating func set(_ id: String, _ key: String, _ number: Double) -> Bool {
        guard let index = document.elements.firstIndex(where: { $0.id == id }), document.elements[index].number(key) != number else { return false }
        var changed = document.elements[index]
        changed.fields[key] = .double(number)
        guard Self.fault(of: changed) == nil else { return false }
        document.elements[index] = changed
        return true
    }

    @discardableResult public mutating func move(_ id: String, toPlace index: Int) -> Bool {
        let places = document.elements.indices.filter { document.elements[$0].type == "place" }
        guard let from = places.firstIndex(where: { document.elements[$0].id == id }), places.indices.contains(index), from != index else { return false }
        var order = places.map { document.elements[$0] }
        order.insert(order.remove(at: from), at: index)
        for (slot, element) in zip(places, order) { document.elements[slot] = element }
        return true
    }
}
