import Foundation
import PersistenceCore
// Blueprint: | `InnerStateAnswer.swift` | `InnerStateAnswer`: feeling, mood, cares, people and the next night as `mind.inner_state` answers them |

struct InnerStateAnswer: DoorAnswer {
    struct Felt: Codable, Sendable {
        let at: String
        let words: String
    }

    struct NamedFeeling: Codable, Sendable {
        let name: String
        let strength: Double
        let since: String
    }

    struct Register: Codable, Sendable {
        let name: String
        let stretch: String
        let until: String?
        let exchangeAt: String
        let source: String
    }

    struct Now: Codable, Sendable {
        let felt: String?
        let about: String?
        let named: NamedFeeling?
        let chosenRegister: Register?
        let feltHistory: [Felt]?
    }

    struct Mood: Codable, Sendable {
        let word: String
        let valence: Double
        let basis: Int?
    }

    struct Chemistry: Codable, Sendable {
        let words: [String]
        let fatigue: Double?
        let timeOfDay: String?
    }

    struct Toward: Codable, Sendable {
        let label: String
        let source: String
        let valenceSign: Int
        let due: String?
        let overdue: Bool
        let startedAt: String?
    }

    struct OpenQuestion: Codable, Sendable {
        let number: Int
        let question: String
        let since: String?
    }

    struct Care: Codable, Sendable {
        let id: String
        let about: String
        let depth: String
        let with: [String]
        let felt: String?
        let charge: Double
        let open: String?
        let openSince: String?
        let alsoOpen: [OpenQuestion]?
        let stance: String?
        let because: String?
        let wouldChangeMind: String?
    }

    struct FeltMoment: Codable, Sendable {
        let when: String
        let ageHours: Double
        let subject: String?
        let selection: String
        let valence: Double
        let arousal: Double
        let warmth: Double
    }

    struct Expectation: Codable, Sendable {
        let label: String
        let due: String
        let valenceSign: Int
    }

    struct PersonDay: Codable, Sendable {
        let title: String?
        let claims: [String]
    }

    struct Trait: Codable, Sendable {
        let iTendTo: String
        let when: String
        let shownBy: [String]
    }

    struct StoryLine: Codable, Sendable {
        let line: String
        let shownBy: [String]
    }

    struct Person: Codable, Sendable {
        let person: String
        let line: String
    }

    struct Dream: Codable, Sendable {
        let mood: String
        let date: String
    }

    let now: Now
    let mood: Mood
    let disposition: Mood
    let body: Chemistry
    let toward: Toward?
    let cares: [Care]
    let feltMoments: [FeltMoment]
    let expectations: [Expectation]
    var personDay: PersonDay?
    let people: [Person]
    let peopleUnavailable: String?
    let traits: [Trait]
    let story: [StoryLine]
    let selfNight: String?
    let selfUnavailable: String?
    let lastNight: Dream?
    var nextNight: NextNight?
    let growthWeek: [String]?
    let careHistory: [String]?
    let registerChoices: [Register]?
    let registerChoicesUnavailable: String?
    let generatedAt: String
    let detail: String
    var fullDetail: String?
    let windowHours: Double
    let windowHoursNote: String?
    var onScreen: String?
}

struct NextNight: DoorAnswer {
    let state: String
    let reason: String?
    let at: String?
    let hereSince: String?
    let awayMinutes: Double?
    let activeShare: Double?
    let hoursSinceNight: Double?

    init(unavailable reason: String) {
        state = "unavailable"
        self.reason = reason
        at = nil
        hereSince = nil
        awayMinutes = nil
        activeShare = nil
        hoursSinceNight = nil
    }

    init(_ sensed: JSONValue) {
        let fields = sensed.objectValue ?? [:], rest = fields["rest"]?.objectValue ?? [:]
        func clock(_ value: JSONValue?) -> String? {
            value?.doubleValue.map { NativeTimestampFormat.plainZulu(Date(timeIntervalSince1970: $0)) }
        }
        state = fields["state"]?.stringValue ?? "available"
        reason = fields["reason"]?.stringValue
        at = clock(fields["at"])
        hereSince = clock(fields["hereSince"])
        awayMinutes = rest["awayMinutes"]?.doubleValue
        activeShare = rest["activeShare"]?.doubleValue
        hoursSinceNight = rest["hoursSinceNight"]?.doubleValue
    }
}
