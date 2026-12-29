import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MemoryRoot.swift` | `MemoryRoot`: a telling, its attested teller, its steering principals and whose words were read before it; codec, union, lines and short lead form |

public struct MemoryRoot: Sendable, Hashable, Codable {
    public enum How: String, Sendable, Codable, CaseIterable {
        case told, noticed, inferred, verified, remembered, kept
        case keptReply = "kept_reply"

        public static let stated: [How] = [.told, .noticed, .inferred, .verified, .remembered]
    }

    public struct Telling: Sendable, Equatable {
        public let how: How
        public let by: String?
        public let since: Date?
        public let quoted: Bool
        package let teller: String?

        public init(how: How, by: String? = nil, since: Date? = nil, quoted: Bool = false) {
            self.how = how
            self.by = by
            self.since = since
            self.quoted = quoted
            self.teller = nil
        }

        package init(teller: String, name: String?, quoted: Bool = false) {
            self.how = .told
            self.by = name.flatMap(MemoryRoot.validName)
            self.since = nil
            self.quoted = quoted
            self.teller = teller
        }

        public var restatesOwnPast: Bool { how == .remembered || since != nil }
    }

    public struct Unreadable: Error, LocalizedError, Sendable {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
        public var errorDescription: String? { "Memory roots are unreadable: \(reason)" }
    }

    public static let key = "roots"
    public static let nameLimit = 80
    package static let nameForm = "a name of at most \(nameLimit) characters using letters, digits, spaces, periods, hyphens, apostrophes and commas"

    public let how: How
    public let by: String?
    public let at: String
    public let written: String
    public let through: [String]
    package let teller: String?
    package let from: [String]
    private static let fromHeld = 6

    public init(how: How, by: String?, at: String, written: String, through: [String]) {
        self.init(how: how, by: by, at: at, written: written, through: through, teller: nil)
    }

    package init(how: How, by: String?, at: String, written: String, through: [String], teller: String?, from: [String] = []) {
        self.how = how
        self.by = by
        self.at = at
        self.written = written
        self.through = Array(Set(through.filter { !$0.isEmpty })).sorted()
        self.teller = teller
        self.from = Array(from.filter { !$0.isEmpty }.suffix(Self.fromHeld))
    }

    public var date: Date? { NativeTimestampFormat.parseISO8601FractionalFirst(at) }

    public static func validName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= nameLimit else { return nil }
        let allowed = name.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || " .-',".unicodeScalars.contains(scalar)
        }
        return allowed ? name : nil
    }

    public static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private enum CodingKeys: String, CodingKey { case how, by, at, written, through, teller, from }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var fields: [String: JSONValue] = [:]
        for key in container.allKeys {
            fields[key.rawValue] = try container.decodeIfPresent(JSONValue.self, forKey: key)
        }
        self = try Self.decode(.object(fields))
    }

    public func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }

    public var json: JSONValue {
        var fields: [String: JSONValue] = ["how": .string(how.rawValue), "at": .string(at), "written": .string(written),
                                           "through": .array(through.map(JSONValue.string))]
        if let by { fields["by"] = .string(by) }
        if let teller { fields["teller"] = .string(teller) }
        if !from.isEmpty { fields["from"] = .array(from.map(JSONValue.string)) }
        return .object(fields)
    }

    public static func decode(_ value: JSONValue) throws -> MemoryRoot {
        guard case .object(let fields) = value else { throw Unreadable("a root is not an object") }
        let extra = fields.keys.filter { CodingKeys(rawValue: $0) == nil }
        guard extra.isEmpty else { throw Unreadable("a root holds unknown fields \(extra.sorted().joined(separator: ", "))") }
        guard case .string(let rawHow)? = fields["how"], let how = How(rawValue: rawHow) else {
            throw Unreadable("how is not one of \(How.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        var by: String?
        switch fields["by"] {
        case nil, .null?: by = nil
        case .string(let name)? where validName(name) == name: by = name
        default: throw Unreadable("by must be \(nameForm)")
        }
        guard case .string(let at)? = fields["at"], NativeTimestampFormat.parseISO8601FractionalFirst(at) != nil else {
            throw Unreadable("at is not an ISO-8601 time")
        }
        guard case .string(let written)? = fields["written"], NativeTimestampFormat.parseISO8601FractionalFirst(written) != nil else {
            throw Unreadable("written is not an ISO-8601 time")
        }
        guard case .array(let values)? = fields["through"] else { throw Unreadable("through is not a list") }
        let through = try values.map { value -> String in
            guard case .string(let principal) = value, !principal.isEmpty else { throw Unreadable("through holds a principal that is not a name") }
            return principal
        }
        let teller: String?
        switch fields["teller"] {
        case nil, .null?: teller = nil
        case .string(let principal)? where how == .told && !principal.isEmpty: teller = principal
        default: throw Unreadable("a teller requires a nonempty identity and a told root")
        }
        let from: [String]
        switch fields["from"] {
        case nil, .null?: from = []
        case .array(let labels)? where labels.allSatisfy({ $0.stringValue?.isEmpty == false }): from = labels.compactMap(\.stringValue)
        default: throw Unreadable("from is not a list of names")
        }
        return MemoryRoot(how: how, by: by, at: at, written: written, through: through, teller: teller, from: from)
    }

    public static func roots(in metadata: JSONValue?) throws -> [MemoryRoot] {
        guard case .object(let fields)? = metadata, let value = fields[key] else { throw Unreadable("no roots are recorded") }
        guard case .array(let values) = value, !values.isEmpty else { throw Unreadable("roots is not a nonempty list") }
        return try values.map(decode)
    }

    public static func setting(_ roots: [MemoryRoot], in metadata: JSONValue?) -> JSONValue {
        var fields: [String: JSONValue] = [:]
        if case .object(let current)? = metadata { fields = current }
        fields[key] = .array(roots.map(\.json))
        return .object(fields)
    }

    public enum Reading: Sendable, Equatable {
        case held([MemoryRoot])
        case unreadable(String)
    }

    public static func reading(_ metadata: JSONValue?) -> Reading {
        do { return .held(try roots(in: metadata)) } catch let error as Unreadable { return .unreadable(error.reason) } catch {
            return .unreadable(error.localizedDescription)
        }
    }


    public func day(in calendar: Calendar) -> String {
        guard let date else { return at }
        return NativeTimestampFormat.calendarDay(date, calendar: calendar)
    }

    public func isSame(as other: MemoryRoot) -> Bool {
        let calendar = Self.calendar(in: .current)
        return how == other.how && by?.lowercased() == other.by?.lowercased() && through == other.through && teller == other.teller && from == other.from
            && day(in: calendar) == other.day(in: calendar)
    }

    public static func union(_ groups: [[MemoryRoot]]) -> [MemoryRoot] {
        var out: [MemoryRoot] = []
        for root in ordered(groups.flatMap { $0 }) where !out.contains(where: { $0.isSame(as: root) }) {
            out.append(root)
        }
        return out
    }

    public static func ordered(_ roots: [MemoryRoot]) -> [MemoryRoot] {
        guard roots.count > 1 else { return roots }
        return roots.map { (root: $0, date: $0.date ?? .distantFuture) }.sorted { $0.date < $1.date }.map { $0.root }
    }

    public static func firstKnown(_ roots: [MemoryRoot]) -> MemoryRoot? {
        guard roots.count > 1 else { return roots.first }
        return roots.lazy.map { (root: $0, date: $0.date ?? .distantFuture) }.min { $0.date < $1.date }?.root
    }

    private var byInLine: String? {
        by.map { $0.unicodeScalars.contains(",") ? "\"\($0)\"" : $0 }
    }

    package var toldByPerson: Bool { how == .told && teller == nil && through.isEmpty && from.isEmpty }

    private var reading: String { from.isEmpty ? "" : ", after reading " + WhoseWords.shown(from, limit: 2).joined(separator: " and ") }

    public func line(calendar: Calendar) -> String { stated(on: day(in: calendar)) + reading }

    private func stated(on date: String) -> String {
        switch how {
        case .told: return byInLine.map { "\($0) told me on \(date)" } ?? "I was told this on \(date)"
        case .noticed: return "I noticed this on \(date)"
        case .inferred: return "I worked this out on \(date)"
        case .verified: return "I checked this on \(date)"
        case .remembered: return byInLine.map { "From \($0), I've known this since \(date)" } ?? "I've known this since \(date)"
        case .keptReply: return "The user kept my reply on \(date)"
        case .kept: return "I've kept this since \(date)" + (from.isEmpty ? "; where it came from isn't recorded" : "")
        }
    }

    public func lead(calendar: Calendar) -> String { brief(on: day(in: calendar)) + reading }

    private func brief(on date: String) -> String {
        switch how {
        case .told: return byInLine.map { "\($0) told me \(date)" } ?? "I was told it \(date)"
        case .noticed: return "I noticed it \(date)"
        case .inferred: return "I worked it out \(date)"
        case .verified: return "I checked it \(date)"
        case .remembered: return byInLine.map { "from \($0), known since \(date)" } ?? "known since \(date)"
        case .keptReply: return "my reply, kept by the user on \(date)"
        case .kept: return "kept since \(date)" + (from.isEmpty ? ", source unrecorded" : "")
        }
    }

    public static func lead(of roots: [MemoryRoot], calendar: Calendar) -> String? {
        let sorted = ordered(roots)
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let parts = sorted.count <= 3 ? sorted.map { $0.lead(calendar: calendar) }
            : [first.lead(calendar: calendar), last.lead(calendar: calendar), "+\(sorted.count - 2) more"]
        return parts.joined(separator: "; ")
    }
}
