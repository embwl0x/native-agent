import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `PersonRhythm.swift` | `PersonRhythm`: zone-bound daily evidence, standing claims and break identities |

public struct PersonRhythm: Codable, Sendable, Equatable {
    public struct Activity: Codable, Sendable, Equatable {
        public var at: Date
        public var door: String
        public init(at: Date, door: String) { self.at = at; self.door = String(door.prefix(64)) }
    }
    public struct Bin: Codable, Sendable, Equatable {
        public var active = 0.0
        public var observed = 0.0
        var squared = 0.0
        mutating func fade(_ factor: Double) {
            active *= factor; observed *= factor; squared *= factor * factor
        }
        var tries: Int {
            get throws {
                guard active.isFinite, observed.isFinite, squared.isFinite,
                      active >= 0, observed >= active, squared >= 0, squared <= observed else {
                    throw CocoaError(.coderReadCorrupt)
                }
                _ = try PersonRhythm.count(observed)
                return try squared > 0 ? PersonRhythm.count(min(observed, observed * observed / squared)) : 0
            }
        }
    }
    struct Day: Codable, Sendable, Equatable {
        var at: Date
        var observed = Array(repeating: 0.0, count: 24)
        var activity: [Activity] = []
        var completeStart = true
    }
    public struct Claim: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case quiet, startsBy, activeIn }
        public var kind: Kind
        public var from: Int
        public var to: Int
        public var confidence: Double
        var isValid: Bool {
            (0..<24).contains(from) && (0..<(kind == .startsBy ? 1440 : 24)).contains(to)
                && confidence.isFinite && (0...1).contains(confidence)
        }
        public func contains(hour: Int) -> Bool {
            from < to ? (from..<to).contains(hour) : hour >= from || hour < to
        }
        public func words(person: String) -> String {
            guard isValid else { return "The user's rhythm claim is invalid; its time is unavailable." }
            switch kind {
            case .quiet: return "\(person) is usually quiet from \(PersonRhythm.time(from * 60)) to \(PersonRhythm.time(to * 60))."
            case .startsBy: return "\(person) is usually up by \(PersonRhythm.time(to))."
            case .activeIn: return "\(person) is usually active around \(PersonRhythm.time(from * 60))."
            }
        }
    }
    public struct Break: Codable, Sendable, Equatable {
        public var at: Date
        public var claim: Claim
        public let observationTimeZone: String?

        public init(at: Date, claim: Claim, timeZone: TimeZone) {
            self.at = at
            self.claim = claim
            self.observationTimeZone = timeZone.identifier
        }

        var isValid: Bool {
            at.timeIntervalSinceReferenceDate.isFinite && claim.isValid
                && (observationTimeZone.map { TimeZone(identifier: $0) != nil } ?? true)
        }

        public func words(person: String) -> String {
            guard claim.isValid else { return "The user's pending rhythm claim is invalid; its time is unavailable." }
            guard let observationTimeZone, let zone = TimeZone(identifier: observationTimeZone) else {
                let observation = claim.kind == .quiet
                    ? "\(person) was active during their usual quiet hours."
                    : "I hadn't heard from \(person) by their usual start time."
                return "\(observation) \(claim.words(person: person))"
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let minute = calendar.component(.hour, from: at) * 60 + calendar.component(.minute, from: at)
            if claim.kind == .quiet {
                return """
                    \(person) is up at \(PersonRhythm.time(minute)); \(person) is usually quiet from \(PersonRhythm.time(claim.from * 60)) to \
                    \(PersonRhythm.time(claim.to * 60)).
                    """
            }
            return """
                It's \(PersonRhythm.time(minute)) and I haven't heard from \(person) today; \(person) is usually up by \
                \(PersonRhythm.time(claim.to)).
                """
        }
    }
    public private(set) var bins = Array(repeating: Bin(), count: 24)
    public private(set) var claims: [Claim] = []
    public private(set) var starts: [Date] = []
    var days: [Day] = []
    var carried = Array(repeating: Bin(), count: 24)
    var carriedAt: Date
    public var lastTurnKey: String?
    public var breaks: [String: Date] = [:]
    public var pending: [String: Break] = [:]
    public var metDay: Date?
    public private(set) var timeZone: String
    public init(at: Date) { carriedAt = at; timeZone = TimeZone.current.identifier }

    public static func path(_ root: URL) -> URL { root.appendingPathComponent("mind/rhythm.json") }
    private static func saved(_ root: URL) -> Kept<Self?> {
        .at(path(root), empty: nil, form: .json { value in
            guard let value, value.bins.count == 24, value.carried.count == 24,
                  TimeZone(identifier: value.timeZone) != nil, value.days.count <= 64,
                  value.carriedAt.timeIntervalSinceReferenceDate.isFinite, value.starts.count <= 64,
                  value.starts.allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite }),
                  value.breaks.values.allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite }),
                  value.pending.values.allSatisfy(\.isValid),
                  value.metDay?.timeIntervalSinceReferenceDate.isFinite ?? true,
                  value.claims.count <= 3, value.claims.allSatisfy(\.isValid),
                  value.days.allSatisfy({ $0.observed.count == 24 && $0.activity.count <= 24
                      && $0.at.timeIntervalSinceReferenceDate.isFinite
                      && $0.activity.allSatisfy { $0.at.timeIntervalSinceReferenceDate.isFinite }
                      && $0.observed.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
                  }) else { throw CocoaError(.coderReadCorrupt) }
            for bin in value.bins + value.carried { _ = try bin.tries }
        })
    }
    public static func load(_ root: URL) throws -> Self? { try saved(root).read() }
    private static func count(_ value: Double) throws -> Int {
        guard value.isFinite, value >= 0, let count = Int(exactly: value.rounded(.down)) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return count
    }
    public func save(_ root: URL) throws { try Self.saved(root).edit(.startOver) { $0 = self } }
    private mutating func day(_ at: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: at)
        if let i = days.firstIndex(where: { $0.at == start }) { return i }
        days.append(Day(at: start))
        return days.count - 1
    }
    public mutating func activity(_ value: Activity) {
        let calendar = Calendar.current
        rebucket(to: calendar)
        activity(value, calendar: calendar)
    }
    private mutating func activity(_ value: Activity, calendar: Calendar) {
        let i = day(value.at, calendar: calendar), hour = calendar.component(.hour, from: value.at)
        days[i].observed[hour] = 1
        if let old = days[i].activity.firstIndex(where: { calendar.component(.hour, from: $0.at) == hour }) {
            if value.at < days[i].activity[old].at { days[i].activity[old] = value }
        } else { days[i].activity.append(value) }
    }
    public mutating func observed(from: Date, to: Date, present: Bool) {
        let calendar = Calendar.current
        rebucket(to: calendar)
        var cursor = max(from, to.addingTimeInterval(-31 * 86_400))
        while cursor < to, let interval = calendar.dateInterval(of: .hour, for: cursor) {
            let end = min(to, interval.end), i = day(cursor, calendar: calendar)
            let hour = calendar.component(.hour, from: cursor)
            days[i].observed[hour] = min(1, days[i].observed[hour] + end.timeIntervalSince(cursor) / interval.duration)
            if present { activity(Activity(at: cursor, door: "presence"), calendar: calendar) }
            cursor = end
        }
    }
    public mutating func coldStart(_ rows: [Activity], at: Date) throws {
        for row in rows { activity(row) }
        let today = Calendar.current.startOfDay(for: at)
        let first = days.map(\.at).min()
        for i in days.indices {
            if days[i].at == first { days[i].completeStart = false }
            if days[i].at < today, days[i].at != first { days[i].observed = Array(repeating: 1, count: 24) }
        }
        try recompute(at: at)
    }
    private mutating func rebucket(to calendar: Calendar) {
        if timeZone != calendar.timeZone.identifier, let zone = TimeZone(identifier: timeZone) {
            var oldCalendar = calendar
            oldCalendar.timeZone = zone
            let oldDays = days
            days = []
            carried = Array(repeating: Bin(), count: 24)
            for old in oldDays {
                for h in 0..<24 where old.observed[h] > 0 {
                    guard let instant = oldCalendar.date(bySettingHour: h, minute: 0, second: 0, of: old.at) else { continue }
                    let i = day(instant, calendar: calendar), hour = calendar.component(.hour, from: instant)
                    days[i].observed[hour] = min(1, days[i].observed[hour] + old.observed[h])
                    days[i].completeStart = days[i].completeStart && old.completeStart
                }
                for event in old.activity { activity(event, calendar: calendar) }
            }
            timeZone = calendar.timeZone.identifier
        }
    }
    public mutating func recompute(at: Date) throws {
        let calendar = Calendar.current
        rebucket(to: calendar)
        guard let cutoff = calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: at)) else {
            throw CocoaError(.coderReadCorrupt)
        }
        let fade = pow(0.5, max(0, at.timeIntervalSince(carriedAt)) / (7 * 86_400))
        for i in carried.indices { carried[i].fade(fade) }
        carriedAt = at
        func contribution(_ day: Day, into bins: inout [Bin]) {
            let weight = pow(0.5, max(0, at.timeIntervalSince(day.at)) / (7 * 86_400))
            let active = Set(day.activity.map { calendar.component(.hour, from: $0.at) })
            for h in 0..<24 {
                let observed = day.observed[h] * weight
                bins[h].observed += observed
                bins[h].squared += observed * observed
                if active.contains(h) { bins[h].active += weight }
            }
        }
        for day in days where day.at < cutoff { contribution(day, into: &carried) }
        days.removeAll { $0.at < cutoff }
        bins = carried
        for day in days { contribution(day, into: &bins) }
        for bin in bins { _ = try bin.tries }
        breaks = breaks.filter { $0.value >= cutoff }
        pending = pending.filter { $0.value.at >= cutoff }
        let quiet = bins.map { $0.observed > 0 && $0.active / $0.observed <= 0.1 }
        var run: (from: Int, length: Int)?
        for h in 0..<24 where quiet[h] && !quiet[(h + 23) % 24] {
            var length = 0
            while length < 24 && quiet[(h + length) % 24] { length += 1 }
            if length > (run?.length ?? 0) { run = (h, length) }
        }
        let quietEnd = run.map { ($0.from + $0.length) % 24 } ?? 0
        starts = days.filter { $0.completeStart }.compactMap { day in
            day.activity.filter { calendar.component(.hour, from: $0.at) >= quietEnd }.map(\.at).min()
        }.sorted()
        let activeCandidate = days.count >= 21 ? bins.indices.max(by: {
            bins[$0].active / max(1, bins[$0].observed) < bins[$1].active / max(1, bins[$1].observed)
        }) : nil
        let among = (run == nil ? 0 : 1) + (starts.isEmpty ? 0 : 1) + (activeCandidate == nil ? 0 : 1)
        func standing(_ hits: Int, _ tries: Int) -> Double? {
            let result = NativeAgentCore.Expectation.stands(hits: hits, tries: tries, cHit: 1, cMiss: 0.5, among: among)
            return result.stands ? result.lower : nil
        }
        claims = []
        if let run {
            let hours = (0..<run.length).map { (run.from + $0) % 24 }
            let tries = try hours.map { try bins[$0].tries }.min() ?? 0
            let rate = hours.map { 1 - bins[$0].active / bins[$0].observed }.min() ?? 0
            if let lower = standing(try Self.count(Double(tries) * rate), tries) {
                claims.append(Claim(kind: .quiet, from: run.from, to: quietEnd, confidence: lower))
            }
        }
        let weights = starts.map { pow(0.5, max(0, at.timeIntervalSince($0)) / (7 * 86_400)) }
        let sum = weights.reduce(0, +), squared = weights.reduce(0) { $0 + $1 * $1 }
        let n = try squared > 0 ? Self.count(min(sum, sum * sum / squared)) : 0
        let timed = zip(starts, weights).map {
            (minute: calendar.component(.hour, from: $0.0) * 60 + calendar.component(.minute, from: $0.0), weight: $0.1)
        }.sorted { $0.minute < $1.minute }
        var mass = 0.0
        let upper = timed.first { value in mass += value.weight; return mass >= sum * 0.95 }?.minute
        let hitWeight = upper.map { upper in timed.filter { $0.minute <= upper }.reduce(0) { $0 + $1.weight } } ?? 0
        let hits = try sum > 0 ? min(n, Self.count(Double(n) * (hitWeight / sum) + 1e-9)) : 0
        if let upper, let lower = standing(hits, n) {
            claims.append(Claim(kind: .startsBy, from: 0, to: upper, confidence: lower))
        }
        if let h = activeCandidate, bins[h].observed > 0 {
            let n = try bins[h].tries
            let hits = try Self.count(Double(n) * (bins[h].active / bins[h].observed))
            if let lower = standing(hits, n) { claims.append(Claim(kind: .activeIn, from: h, to: (h + 1) % 24, confidence: lower)) }
        }
    }
    public var nightCenterHour: Double? {
        var x = 0.0, y = 0.0
        for (hour, bin) in bins.enumerated() where bin.observed > 0 {
            let angle = 2 * Double.pi * (Double(hour) + 0.5) / 24
            x += bin.active / bin.observed * cos(angle)
            y += bin.active / bin.observed * sin(angle)
        }
        guard x != 0 || y != 0 else { return nil }
        let day = atan2(y, x) * 24 / (2 * Double.pi)
        return (day + 36).truncatingRemainder(dividingBy: 24)
    }

    public func usualQuiet(from: Date, to: Date) -> TimeInterval {
        guard to > from, to.timeIntervalSince(from) < 86_400, bins.count == 24, let zone = TimeZone(identifier: timeZone) else { return 0 }
        var calendar = Calendar.current
        calendar.timeZone = zone
        var quiet = 0.0, cursor = from
        while cursor < to, let hour = calendar.dateInterval(of: .hour, for: cursor) {
            let end = min(to, hour.end), bin = bins[calendar.component(.hour, from: cursor)]
            if (bin.observed - 1 - bin.active) / (bin.observed + 1) > 0.5 { quiet += end.timeIntervalSince(cursor) }
            cursor = end
        }
        return quiet
    }
    public func started(on day: Date) -> Bool {
        starts.contains { Calendar.current.isDate($0, inSameDayAs: day) }
    }
    public func met(_ day: Date) -> Bool { metDay.map { $0 >= day } ?? false }
    public func beganAfterNight(on day: Date) -> Date? {
        guard bins.contains(where: { $0.observed > 0 && $0.active / $0.observed <= 0.1 }),
              days.contains(where: { $0.at < day && !$0.activity.isEmpty }) else { return nil }
        return starts.first { Calendar.current.isDate($0, inSameDayAs: day) }
    }
    public static func time(_ minute: Int) -> String {
        guard (0..<1440).contains(minute) else { return "time unavailable" }
        let hour = minute / 60
        return unsafe String(format: "%d:%02d %@", (hour + 11) % 12 + 1, minute % 60, hour < 12 ? "AM" : "PM")
    }
}
