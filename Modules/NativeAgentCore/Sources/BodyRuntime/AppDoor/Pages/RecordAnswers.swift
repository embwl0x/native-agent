import PersistenceCore
import SenseCore
// Blueprint: | `RecordAnswers.swift` | What reading the agent's own record, letting a reply go, reporting a blocker and restoring ability state answer |

struct RecordReading: DoorAnswer {
    struct Group: Codable, Sendable {
        let value: String
        let count: Int
        let first: String
        let last: String
    }

    struct Looks: Codable, Sendable {
        let count: Int
        let readWith: ActionCall
    }

    let of: String
    let matchedTotal: Int
    var first: String?
    var last: String?
    var by: String?
    var groups: [Group]?
    var groupsOmitted: Int?
    var looks: Looks?
    var items: [JSONValue]?
    var returned: Int?
    var selected: Int?
    var hasMore: Bool?
    var next: [String: JSONValue]?
    var gaps: [RecordGap]?
    var keptFrom: String?
    var messages: [ExperienceStore.MessageTurn]?
    var notebook: JSONValue?
}

struct RecordDetail: DoorAnswer {
    let seq: Int64
    let at: String
    let source: String
    let kind: String
    let subject: String
    let once: String?
    var row: JSONValue?
    var rowClipped: String?
    var clipped: Bool?
    var rowBytes: Int?
}

struct RecordGap: DoorAnswer {
    let error: String
    var id: String?
    var event: Int64?
    var detail: RecordDetail?
    var remedy: JSONValue?
}

struct ReplyLetGo: DoorAnswer {
    let id: String
    let letGo: String
    var delivery: String?
}

struct DetailAnswer: DoorAnswer {
    let detail: String
}
