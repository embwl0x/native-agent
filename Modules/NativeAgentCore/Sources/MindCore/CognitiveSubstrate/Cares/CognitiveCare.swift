import Foundation
import SenseCore
import PersistenceCore

// Blueprint: | `CognitiveCare.swift` | Care stance, relationships, depth and bounded story; open questions with when each was asked, durable merge links |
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
        public var closed: [Question]?
        public var question: UUID?
        public var answered: Bool?
        public var understood: String?
        public var pressure: Pressure?
        var sharedAt: Date?
        var move: UUID?
        package var project: Project?

        package struct Project: Sendable, Equatable, Codable {
            package let handle: String
            package let opening: String
            package let pointer: String
        }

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
    public enum Origin: Sendable, Equatable, Codable {
        case seed, grown
        case migrated(String)
    }
    public var id: UUID
    public var about: String
    public var with: [String]
    public var depth: Depth
    public var stance: Stance?
    public private(set) var open: String?
    private var asked: [Question]?
    public var story: [Moment]
    public var folded: Folded?
    public var origin: Origin
    public var createdAt: Date
    public var updatedAt: Date
    public var fadedAt: Date?
    public var mergedInto: UUID?
    private var unresolvedLegacyMerge: Bool?
    public var lived: UInt64?
    private var takenUpAt: Date?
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
        self.story = []
        self.folded = nil
        self.origin = origin
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        for moment in story { recordHistory(moment) }
        if let open { ask(open, at: createdAt) }
    }

    public internal(set) var questions: [Question] {
        get { asked ?? open.map { [question($0, askedAt: nil)] } ?? [] }
        set {
            open = newValue.first?.text
            asked = newValue.isEmpty ? nil : newValue
        }
    }

    public var listens: Bool {
        open != nil && mergedInto == nil && unresolvedLegacyMerge != true && letGo == nil
    }

    public var lastTakenUp: Date? {
        [takenUpAt, story.last { $0.by.current == .agent }?.at].compactMap { $0 }.max()
    }

    public func charge(at now: Date) -> Double {
        story.reduce(remainder(at: now).charge) { $0 + movementCharge($1, at: now) }
    }

    public func onMind(at now: Date) -> Double {
        story.reduce(remainder(at: now).onMind) { $0 + onMind($1, at: now) }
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
        return abs(charge(at: now)) * asking
    }

    private var asking: Double { open != nil ? 1.5 : 1 }

    package var recalledStory: [Moment] {
        let openings = Set(story.compactMap { $0.project.map { "exchange:" + $0.opening } })
        return story.filter { $0.project != nil || !openings.contains($0.source) }
    }

    public var lately: String? {
        let lived = recalledStory.filter { !$0.isTouch && !$0.note.isEmpty }.suffix(3)
        return lived.isEmpty ? nil : lived.map { $0.felt.isEmpty ? $0.note : $0.felt + ": " + ($0.understood ?? $0.note) }.joined(separator: " | ")
    }

    public var touchesSinceTakenUp: [Moment] {
        let since = lastTakenUp ?? .distantPast
        return story.filter { $0.isTouch && $0.at > since }
    }

    public var touchedSince: String? {
        let touched = touchesSinceTakenUp
        guard !touched.isEmpty else { return nil }
        let open = questions
        return "touched since by: " + touched.suffix(3).map { moment in
            moment.note + (open.count > 1 ? open.first { $0.id == moment.question }.map { " (about: \($0.text))" } ?? "" : "")
        }.joined(separator: " | ")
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
        takenUpAt = lastTakenUp
        var movements = 0, notes = 0, takeaways = 0
        var older: [Moment] = []
        for index in story.indices.reversed() {
            let item = story[index]
            guard item.depthChange == nil else { continue }
            if item.moved != 0 {
                movements += 1
                if movements > Self.storyMovements { older.append(story.remove(at: index)) }
            } else if item.understood != nil {
                takeaways += 1
                if takeaways > Self.storyNotes { story.remove(at: index) }
            } else if item.answered != true, item.closedGap != true, item.stancePressure == nil, !item.isStanceTransition {
                notes += 1
                if notes > Self.storyNotes { story.remove(at: index) }
            }
        }
        for gone in older.reversed() { fold(gone, at: moment.at) }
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
        absorbFolded(of: other)
        questions = Self.joined(questions, other.questions)
        takenUpAt = [lastTakenUp, other.lastTakenUp].compactMap { $0 }.max()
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
