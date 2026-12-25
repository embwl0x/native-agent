import PersistenceCore
// Blueprint: | `DiaryNight.swift` | `DiaryNight`: one night of the dream diary; `DreamDiaryAnswer`: the night asked for, the nights a search matched, or the index by week |

struct DiaryNight: DoorThing {
    static let kind = "diary_night"
    static let identity = "date"

    struct Dream: Codable, Sendable {
        let title: String
        let dreamtAgainAt: String?
    }

    let date: String
    var text: String?
    var firstLine: String?
    var dreams: [Dream]?
    var archived: Bool?
    var note: String?
}

struct DreamDiaryAnswer: DoorAnswer {
    struct Week: Codable, Sendable {
        let week: String
        let entries: [DiaryNight]
    }

    var night: DiaryNight?
    var found: Bool?
    var entries: [DiaryNight]?
    var weeks: [Week]?
    var matched: Int?
    var scanned: Int?
    var entriesListed: Int?
    var entriesTotal: Int?
    var hasMore: Bool?
}
