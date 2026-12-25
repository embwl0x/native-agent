import Foundation
import PersistenceCore
import MindCore
// Blueprint: | `DreamPayload.swift` | `DreamPayload`, `DreamClaim`, `DreamLesson`: a lesson's replacements bound to the text the dream reviewed, about the act its cited evidence names, claimed by one lesson only; a night's second lesson about one failure folds into the first, and a lesson about a failure already written about takes that lesson's place |

struct DreamLesson: Sendable, Codable {
    let lesson: String
    let from: String
    let kind: String
    let replaces: [String]?
    var reviewed: [String: String]? = nil

    var diaryLine: String { "- \(lesson) (from: \(from))\n" }

    init?(_ value: JSONValue) {
        guard let fields = value.objectValue,
              let lesson = fields["lesson"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              let from = fields["from"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              let kind = fields["kind"]?.stringValue,
              !lesson.isEmpty, lesson.count <= 500, !from.isEmpty, from.count <= 500,
              ["how", "fact"].contains(kind) else { return nil }
        self.lesson = lesson
        self.from = from
        self.kind = kind
        let named = fields["replaces"].flatMap { $0 == .null ? nil : $0 }
        guard named == nil || named?.arrayValue?.allSatisfy({ $0.stringValue != nil }) == true else { return nil }
        replaces = named?.arrayValue?.compactMap { $0.stringValue?.lowercased() }
    }

    private init(lesson: String, from: String, kind: String, replaces: [String], reviewed: [String: String]) {
        (self.lesson, self.from, self.kind, self.replaces, self.reviewed) = (lesson, from, kind, replaces, reviewed)
    }

    func folding(_ second: DreamLesson) -> DreamLesson {
        let named = (replaces ?? []) + (second.replaces ?? [])
        return DreamLesson(lesson: lesson, from: from, kind: kind, replaces: Array(Set(named)).sorted(), reviewed: [:])
    }

    func citing(_ line: String, known: [KnowHow.Shown], claiming: Set<String>, contested: Set<String>) -> DreamLesson {
        let named = known.filter { claiming.contains($0.key) }
        let acts = KnowHow.named(in: line)
        let taken = named.filter { !contested.contains($0.key) && !$0.acts.isDisjoint(with: acts) }
        return DreamLesson(lesson: lesson, from: line, kind: kind, replaces: named.map(\.id),
                           reviewed: Dictionary(taken.map { ($0.id, $0.hash) }, uniquingKeysWith: { first, _ in first }))
    }
}

public struct DreamClaim: Sendable, Codable {
    public var provenance: DreamEntryProvenance
    public var gentle: Bool?
    public var aboutOwner: Bool?

    private enum CodingKeys: String, CodingKey { case gentle; case aboutOwner = "about_owner" }

    public init(from decoder: Decoder) throws {
        provenance = try DreamEntryProvenance(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gentle = try container.decodeIfPresent(Bool.self, forKey: .gentle)
        aboutOwner = try container.decodeIfPresent(Bool.self, forKey: .aboutOwner)
    }

    public func encode(to encoder: Encoder) throws {
        try provenance.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(gentle, forKey: .gentle)
        try container.encode(aboutOwner, forKey: .aboutOwner)
    }

    public static func read(in content: String) -> [DreamClaimSection<Self>] {
        DreamEntryProvenance.readClaims(in: content)
    }
}

struct DreamPayload: Decodable, Sendable {
    typealias Drops = (total: Int, mergesMalformed: Int)
    let title: String
    let summary: String
    let mood: String
    let affect: Double?
    let emergingThemes: [String]
    let surprisingMoments: [String]
    let claims: [DreamClaim]
    private(set) var cares: [String]
    private(set) var lessons: [DreamLesson]
    private let goalsSaid: [QuietGoals.Said]
    private(set) var goals: [QuietGoals.Answer] = []
    private let mergeKeys: [(keep: String?, intoIt: [String], why: String)]
    private let stanceKeys: [(care: String, pressure: [Int], stance: CognitiveCare.Stance)]
    private(set) var careMerges: [CognitiveCareMerge] = []
    private(set) var careStanceChanges: [CognitiveCareStanceChange] = []
    private(set) var traits: [CognitiveSelfKnowledge.Trait]
    private(set) var story: [CognitiveSelfKnowledge.Story]
    private(set) var people: [CognitiveSelfKnowledge.Person]
    let retainedFields: [String: JSONValue]
    var drops: Drops

    mutating func bindCares(to night: CognitiveCareNight?) {
        let keys = night?.keys ?? [:]
        careMerges = Array(mergeKeys.compactMap { merge -> CognitiveCareMerge? in
            let ids = ([merge.keep].compactMap { $0 } + merge.intoIt).compactMap { keys[$0]?.id }
            guard ids.count == merge.intoIt.count + (merge.keep == nil ? 0 : 1) else { return nil }
            return CognitiveCareMerge(keep: merge.keep == nil ? nil : ids[0], intoIt: merge.keep == nil ? ids : Array(ids.dropFirst()), why: merge.why)
        }.prefix(6))
        careStanceChanges = stanceKeys.compactMap { change in
            keys[change.care].map { CognitiveCareStanceChange(care: $0.id, pressure: change.pressure, stance: change.stance) }
        }
        drops.mergesMalformed += mergeKeys.count - careMerges.count
        drops.total += mergeKeys.count - careMerges.count + stanceKeys.count - careStanceChanges.count
        let proposed = traits.count + story.count + people.count + cares.count
        if night?.questions.isEmpty != false { cares = [] }
        traits = Array(traits.filter { $0.shownBy.allSatisfy { night?.selfStoryRefs.contains($0) == true } }.prefix(5))
        story = Array(story.filter { $0.shownBy.allSatisfy { night?.selfChangeRefs.contains($0) == true } }.prefix(5))
        people = Array(people.filter { night?.selfPeople.contains($0.person) == true }.prefix(CognitiveSelfKnowledge.maximumPeople))
        drops.total += proposed - (traits.count + story.count + people.count + cares.count)
    }

    mutating func bindGoals(to shown: [QuietGoals.Shown]) {
        goals = QuietGoals.answers(goalsSaid, to: shown)
        drops.total += goalsSaid.count - goals.count
    }

    mutating func bindLessons(to night: String, known: [KnowHow.Shown]) {
        let given = DreamSurprises.entries(in: night), shown = Set(known.map(\.key)).subtracting([""])
        let offered = lessons.count
        var sound: [(lesson: DreamLesson, cited: String, failure: KnowHow.Failure?)] = []
        for lesson in lessons {
            let cited = lesson.from.hasPrefix(DreamSurprises.entryPrefix)
                ? String(lesson.from.dropFirst(DreamSurprises.entryPrefix.count)) : lesson.from
            guard given.contains(cited), shown.isSuperset(of: lesson.replaces ?? []) else { continue }
            let failure = KnowHow.failure(in: cited)
            if let failure, let first = sound.firstIndex(where: { $0.failure == failure }) {
                sound[first].lesson = sound[first].lesson.folding(lesson)
            } else { sound.append((lesson: lesson, cited: cited, failure: failure)) }
        }
        sound = Array(sound.prefix(5))
        let claims = sound.map { item -> Set<String> in
            let same = known.filter { !$0.key.isEmpty && item.failure != nil && $0.failure == item.failure }.map(\.key)
            return Set(item.lesson.replaces ?? []).union(same)
        }
        let contested = Set(Dictionary(grouping: claims.flatMap { $0 }, by: { $0 }).filter { $0.value.count > 1 }.keys)
        lessons = zip(sound, claims).map { $0.lesson.citing($0.cited, known: known, claiming: $1, contested: contested) }
        drops.total += offered - lessons.count
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case summary
        case mood
        case affect
        case emergingThemes = "emerging_themes"
        case surprisingMoments = "surprising_moments"
        case claims
        case cares
        case lessons
        case goals
        case careMerges = "merge"
        case careStanceChanges = "stance_changes"
        case traits, story, people
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        summary = try container.decode(String.self, forKey: .summary)
        mood = try container.decode(String.self, forKey: .mood)
        affect = try container.decodeIfPresent(Double.self, forKey: .affect)
        if let affect, !affect.isFinite || !(-1...1).contains(affect) {
            throw DecodingError.dataCorruptedError(forKey: .affect, in: container,
                debugDescription: "affect must be null or a number from -1 to 1")
        }
        emergingThemes = try container.decode([String].self, forKey: .emergingThemes)
        surprisingMoments = try container.decode([String].self, forKey: .surprisingMoments)
        claims = try container.decode([DreamClaim].self, forKey: .claims)
        let raw = try decoder.container(keyedBy: JSONKey.self)
        var untouched = Set(raw.allKeys)
        var fields: [String: JSONValue] = [:]
        var counts: Drops = (0, 0)
        func checked<T>(_ key: CodingKeys, transform: (JSONValue) -> T?) throws -> [T] {
            untouched.remove(JSONKey(key.rawValue))
            guard container.contains(key) else { return [] }
            if try container.decodeNil(forKey: key) {
                fields[key.rawValue] = .null
                return []
            }
            guard var values = try? container.nestedUnkeyedContainer(forKey: key) else {
                counts.total += 1
                if key == .careMerges { counts.mergesMalformed += 1 }
                return []
            }
            var kept: [T] = []
            var retained: [JSONValue] = []
            while !values.isAtEnd {
                let item = try values.superDecoder()
                guard let value = (try? JSONValue(from: item)).map(DreamPart.redactOutput),
                      NativeAgentSecretRedactor.secretPath(value) == nil, let decoded = transform(value) else {
                    counts.total += 1
                    if key == .careMerges { counts.mergesMalformed += 1 }
                    continue
                }
                kept.append(decoded)
                retained.append(value)
            }
            fields[key.rawValue] = .array(retained)
            return kept
        }
        cares = try checked(.cares) { $0.stringValue }
        lessons = try checked(.lessons) { value in
            guard let lesson = DreamLesson(value),
                  (try? DreamEntryProvenance.checkProse(lesson.diaryLine)) != nil else { return nil }
            return lesson
        }
        goalsSaid = try checked(.goals, transform: QuietGoals.Said.init)
        mergeKeys = try checked(.careMerges) { value -> (keep: String?, intoIt: [String], why: String)? in
            guard let fields = value.objectValue,
                  let rawIDs = fields["into_it"]?.arrayValue, !rawIDs.isEmpty, rawIDs.count <= 6,
                  let why = fields["why"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !why.isEmpty, why.count <= 500 else { return nil }
            let ids = rawIDs.compactMap(\.stringValue), keep = fields["keep"]?.stringValue
            guard ids.count == rawIDs.count, Set(ids).count == ids.count,
                  keep != nil || fields["keep"] == nil || fields["keep"] == .null else { return nil }
            return (keep: keep, intoIt: ids, why: why)
        }
        stanceKeys = try checked(.careStanceChanges) { value -> (care: String, pressure: [Int], stance: CognitiveCare.Stance)? in
            guard let fields = value.objectValue,
                  let care = fields["care"]?.stringValue,
                  let rawPressure = fields["pressure"]?.arrayValue, !rawPressure.isEmpty,
                  let stance = fields["stance"]?.objectValue,
                  let text = stance["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let because = stance["because"]?.stringValue, let unless = stance["unless"]?.stringValue,
                  [text, because, unless].allSatisfy({ $0.count <= CognitiveCare.stanceCharacters }) else { return nil }
            let pressure = rawPressure.compactMap { entry -> Int? in
                guard let number = entry.exactIntegerValue, number > 0 else { return nil }
                return number
            }
            guard pressure.count == rawPressure.count, Set(pressure).count == pressure.count else { return nil }
            return (care: care, pressure: pressure, stance: CognitiveCare.Stance(text: text, because: because, wouldChangeMind: unless))
        }
        traits = try checked(.traits, transform: CognitiveSelfKnowledge.Trait.init)
        story = try checked(.story, transform: CognitiveSelfKnowledge.Story.init)
        people = try checked(.people, transform: CognitiveSelfKnowledge.Person.init)
        for key in untouched { fields[key.stringValue] = try raw.decode(JSONValue.self, forKey: key) }
        fields["affect"] = fields["affect"] ?? .null
        retainedFields = fields
        drops = counts

        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .title,
                in: container,
                debugDescription: "title must not be blank"
            )
        }
        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .summary,
                in: container,
                debugDescription: "summary must not be blank"
            )
        }
        guard !mood.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .mood,
                in: container,
                debugDescription: "mood must not be blank"
            )
        }
    }
}
