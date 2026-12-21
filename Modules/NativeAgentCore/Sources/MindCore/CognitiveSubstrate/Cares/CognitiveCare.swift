import Foundation
import SenseCore
import PersistenceCore

// Blueprint: | `CognitiveCare.swift` | Care stance, relationships, depth and bounded story; durable merge links retain movement evidence |
public struct CognitiveCare: Sendable, Equatable, Identifiable, Codable {
    public enum Depth: String, Sendable, Equatable, Codable, CaseIterable {
        case now, lately, season, life

        public var halfLife: TimeInterval {
            switch self {
            case .now: return 2 * 3_600
            case .lately: return 12 * 3_600
            case .season: return 2 * 86_400
            case .life: return 4 * 86_400
            }
        }
    }
    public struct Stance: Sendable, Equatable, Codable {
        public var text: String
        public var because: String
        public var wouldChangeMind: String

        public init(text: String, because: String, wouldChangeMind: String) {
            self.text = String(text.prefix(CognitiveCare.stanceCharacters))
            self.because = String(because.prefix(CognitiveCare.stanceCharacters))
            self.wouldChangeMind = String(wouldChangeMind.prefix(CognitiveCare.stanceCharacters))
        }
    }
    public enum Mover: String, Sendable, Equatable, Codable, CaseIterable {
        case them, her, world, agent

        public var current: Self { self == .her ? .agent : self }
    }
    public struct DepthChange: Sendable, Equatable, Codable {
        public var from: Depth
        public var to: Depth
        public init(from: Depth, to: Depth) { self.from = from; self.to = to }
    }
    public struct Moment: Sendable, Equatable, Codable {
        public struct Pressure: Sendable, Equatable, Codable {
            public var before: Double
            public var after: Double
            public var open: Bool
        }
        public var at: Date
        public var moved: Double
        public var by: Mover
        public var who: String?
        public var felt: String
        public var note: String
        public var source: String
        public var depthChange: DepthChange?
        public var stancePressure: Stance?
        public var stanceChange: Stance?
        var relinquishedStance: Bool?
        public var closedGap: Bool?
        public var answered: Bool?
        public var understood: String?
        public var pressure: Pressure?
        var sharedAt: Date?

        var isDreamDiaryMoment: Bool {
            source.hasPrefix("dream_diary/") && source.hasSuffix(".md")
        }

        var isStanceTransition: Bool { stanceChange != nil || relinquishedStance == true }

        public var isTouch: Bool { felt == CognitiveSubstrate.careTouchFelt && by == .world }

        public init(at: Date, moved: Double, by: Mover, who: String? = nil, felt: String, note: String,
                    source: String, depthChange: DepthChange? = nil, stancePressure: Stance? = nil,
                    closedGap: Bool? = nil, stanceChange: Stance? = nil, answered: Bool? = nil) {
            self.at = at
            self.moved = moved.isFinite ? min(1, max(-1, moved)) : 0
            self.by = by.current
            self.who = who
            self.felt = String(felt.prefix(CognitiveCare.feltCharacters))
            self.note = String(note.prefix(CognitiveCare.noteCharacters))
            self.source = source
            self.depthChange = depthChange
            self.stancePressure = stancePressure
            self.stanceChange = stanceChange
            self.closedGap = closedGap
            self.answered = answered
        }
    }
    public struct Folded: Sendable, Equatable, Codable {
        public var count: Int
        public var sumMoved: Double
        public var since: Date
        public var movedDays: [Date]?

        public init(count: Int, sumMoved: Double, since: Date, movedDays: [Date]? = nil) {
            self.count = count
            self.sumMoved = sumMoved
            self.since = since
            self.movedDays = movedDays
        }
        private enum CodingKeys: String, CodingKey { case count, sumMoved, since, movedDays }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let count = try values.decode(Int.self, forKey: .count)
            guard count >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .count, in: values,
                    debugDescription: "A folded movement count cannot be negative")
            }
            self.init(count: count, sumMoved: try values.decode(Double.self, forKey: .sumMoved),
                      since: try values.decode(Date.self, forKey: .since),
                      movedDays: try values.decodeIfPresent([Date].self, forKey: .movedDays))
        }
    }
    public enum Origin: Sendable, Equatable, Codable {
        case seed, grown
        case migrated(String)
    }
    public var id: UUID
    public var about: String
    public var with: [String]
    public var depth: Depth
    public var stance: Stance?
    public var open: String?
    public var story: [Moment]
    public var folded: Folded?
    public var origin: Origin
    public var createdAt: Date
    public var updatedAt: Date
    public var fadedAt: Date?
    public var mergedInto: UUID?
    private var unresolvedLegacyMerge: Bool?
    public var lived: UInt64?
    var foldReceipts: Set<UInt64>? = nil
    public var birthIDs: [UUID]?

    static func survivorID(for id: UUID, among cares: [UUID: Self]) -> UUID? {
        var current = id, seen = Set<UUID>()
        while seen.insert(current).inserted, let care = cares[current] {
            guard let next = care.mergedInto else { return care.unresolvedLegacyMerge == true ? nil : current }
            current = next
        }
        return nil
    }

    static func migratingLegacyMergeLinks(_ cares: [UUID: Self]) -> [UUID: Self] {
        cares.mapValues { original in
            var care = original
            guard care.mergedInto == nil, care.unresolvedLegacyMerge == nil else { return care }
            let lifeApproval = care.story.last { $0.depthChange?.to == .life && $0.source.hasPrefix("approval:") }?.at
            guard let marker = care.story.last(where: { moment in
                (moment.at == care.fadedAt || lifeApproval.map({ $0 >= moment.at }) == true)
                    && moment.isDreamDiaryMoment && moment.by.current == .agent
                    && moment.moved == 0 && moment.felt == "came together" && moment.note.hasPrefix("became part of ")
            }) else { return care }
            let survivors = cares.values.filter { candidate in
                candidate.id != care.id && Set(candidate.with) == Set(care.with)
                    && marker.note == String("became part of \(candidate.about)".prefix(Self.noteCharacters))
                    && candidate.story.contains {
                        $0.at == marker.at && $0.source == marker.source && $0.by.current == .agent
                            && $0.moved == 0 && $0.felt == "came together" && !$0.note.hasPrefix("became part of ")
                    }
            }
            if survivors.count == 1 { care.mergedInto = survivors.first?.id }
            else { care.unresolvedLegacyMerge = true }
            return care
        }
    }

    mutating func migrateLegacyStanceDepartures() {
        for index in story.indices.dropLast() {
            let departure = story[index], arrival = story[index + 1]
            guard departure.relinquishedStance == nil, departure.by.current == .agent, departure.who == nil,
                  departure.moved == 0, departure.felt == "changed my mind", departure.note.hasPrefix("used to think: "),
                  arrival.relinquishedStance == nil, arrival.stanceChange != nil,
                  arrival.at == departure.at, arrival.source == departure.source else { continue }
            story[index].relinquishedStance = true
        }
    }

    public static let aboutCharacters = 120
    public static let stanceCharacters = 200
    public static let openCharacters = 200
    public static let noteCharacters = 120
    public static let understoodCharacters = 240
    public static let feltCharacters = 40
    public static let storyMovements = 24
    public static let storyNotes = storyMovements
    public static let stancePressureDays = 24
    public static let ownerKey = "owner"

    public init(id: UUID, about: String, with: [String] = [], depth: Depth, stance: Stance? = nil,
                open: String? = nil, story: [Moment] = [], origin: Origin, createdAt: Date, updatedAt: Date) {
        self.id = id
        self.about = String(about.prefix(Self.aboutCharacters))
        self.with = with
        self.depth = depth
        self.stance = stance
        self.open = open.map { String($0.prefix(Self.openCharacters)) }
        self.story = []
        self.folded = nil
        self.origin = origin
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        for moment in story { recordHistory(moment) }
    }
    public func charge(at now: Date) -> Double {
        story.reduce(0) { $0 + movementCharge($1, at: now) }
    }

    public func onMind(at now: Date) -> Double {
        story.reduce(0) { $0 + onMind($1, at: now) }
    }

    func onMind(_ moment: Moment, at now: Date) -> Double {
        moment.moved * pow(0.5, max(0, now.timeIntervalSince(moment.at)) / Depth.now.halfLife)
    }

    func movementCharge(_ moment: Moment, at now: Date) -> Double {
        let halfLife = depth.halfLife
        let elapsed = max(0, now.timeIntervalSince(moment.at))
        guard let sharedAt = moment.sharedAt else {
            return moment.moved * pow(0.5, elapsed / halfLife)
        }
        let beforeShare = min(elapsed, max(0, sharedAt.timeIntervalSince(moment.at)))
        let factor = moment.moved < 0 ? 0.90 : 1.05
        let exponent = beforeShare / halfLife + (elapsed - beforeShare) / (halfLife * factor)
        return moment.moved * pow(0.5, exponent)
    }
    public func pressure(at now: Date) -> Double {
        guard depth != .life || open != nil else { return 0 }
        return abs(charge(at: now)) * (open != nil ? 1.5 : 1)
    }

    public var touchesSinceTakenUp: [Moment] {
        let since = story.last { $0.by.current == .agent }?.at ?? .distantPast
        return story.filter { $0.isTouch && $0.at > since }
    }

    public var touchedSince: String? {
        let touched = touchesSinceTakenUp
        return touched.isEmpty ? nil : "touched since by: " + touched.suffix(3).map(\.note).joined(separator: " | ")
    }
    public mutating func record(_ moment: Moment, changing: (inout CognitiveCare) -> Void = { _ in }) {
        let before = pressure(at: moment.at)
        changing(&self)
        recordHistory(moment)
        if let index = story.lastIndex(of: moment) {
            let transition = Moment.Pressure(before: before, after: pressure(at: moment.at), open: open != nil)
            story[index].pressure = transition
        }
    }

    mutating func finishPressureTransition(from previous: Self, at: Date, source: String) {
        guard let index = story.lastIndex(where: { $0.at == at && $0.source == source }) else { return }
        let transition = Moment.Pressure(before: previous.pressure(at: at), after: pressure(at: at), open: open != nil)
        story[index].pressure = transition
    }

    private mutating func recordHistory(_ moment: Moment) {
        story.insert(moment, at: story.lastIndex(where: { $0.at <= moment.at }).map { $0 + 1 } ?? 0)
        updatedAt = max(updatedAt, moment.at)
        while story.filter({ $0.depthChange == nil && $0.moved != 0 }).count > Self.storyMovements,
              let oldest = story.firstIndex(where: { $0.depthChange == nil && $0.moved != 0 }) {
            let gone = story.remove(at: oldest)
            let calendar = Calendar.current
            let dates = (folded?.movedDays ?? []) + [gone.at]
            let days = Dictionary(dates.map { (calendar.startOfDay(for: $0), $0) },
                                  uniquingKeysWith: max).values.sorted()
            let count = folded?.count ?? 0
            folded = Folded(count: count < Int.max ? count + 1 : Int.max, sumMoved: (folded?.sumMoved ?? 0) + gone.moved,
                            since: min(folded?.since ?? gone.at, gone.at),
                            movedDays: Array(days))
        }
        while story.filter({ $0.depthChange == nil && $0.moved == 0 && $0.answered != true && $0.closedGap != true && $0.stancePressure == nil
            && !$0.isStanceTransition && $0.understood == nil }).count > Self.storyNotes,
              let oldest = story.firstIndex(where: { $0.depthChange == nil && $0.moved == 0 && $0.answered != true
                  && $0.closedGap != true && $0.stancePressure == nil
                  && !$0.isStanceTransition && $0.understood == nil }) {
            story.remove(at: oldest)
        }
        while story.filter({ $0.understood != nil }).count > Self.storyNotes,
              let oldest = story.firstIndex(where: { $0.understood != nil }) {
            story.remove(at: oldest)
        }
        let calendar = Calendar.current
        var daily: [Date: [Stance]] = [:]
        for index in story.indices.reversed() {
            guard let stance = story[index].stancePressure else { continue }
            let day = calendar.startOfDay(for: story[index].at)
            if daily[day]?.contains(stance) == true {
                story.remove(at: index)
            } else { daily[day, default: []].append(stance) }
        }
        let days = daily.keys.sorted()
        if days.count > Self.stancePressureDays {
            let oldest = days[days.count - Self.stancePressureDays]
            story.removeAll { $0.stancePressure != nil && calendar.startOfDay(for: $0.at) < oldest }
        }
    }

    mutating func absorbHistory(of other: Self) {
        story = (story + other.story.map { var moment = $0; moment.pressure = nil; return moment }).sorted { $0.at < $1.at }
        if let incoming = other.folded {
            if let existing = folded {
                let total = existing.count.addingReportingOverflow(incoming.count)
                folded = Folded(count: total.overflow ? Int.max : total.partialValue,
                                sumMoved: existing.sumMoved + incoming.sumMoved,
                                since: min(existing.since, incoming.since),
                                movedDays: Array(Set((existing.movedDays ?? []) + (incoming.movedDays ?? []))).sorted())
            } else { folded = incoming }
        }
        updatedAt = max(updatedAt, other.updatedAt)
        lived = [lived, other.lived].compactMap { $0 }.max()
        if let otherReceipts = other.foldReceipts {
            foldReceipts = (foldReceipts ?? []).union(otherReceipts)
        }
        let aliases = Set((birthIDs ?? []) + (other.birthIDs ?? []) + [other.id])
        birthIDs = aliases.isEmpty ? nil : aliases.sorted { $0.uuidString < $1.uuidString }
        if other.depth.halfLife > depth.halfLife { depth = other.depth }
    }
}
