import PersistenceCore
// Blueprint: | `WorkContext.swift` | What is known of a topic: its Desk items, its saved messages and its mail, each with how complete it is |

struct WorkContext: DoorAnswer {
    struct Work: Codable, Sendable {
        let status: String
        var items: [DeskEntry]?
        var matchedCount: Int?
        var hasMore: Bool?
        var offset: Int?
        var lastChange: String?
        var nextRead: DoorRead?
        var meaning: String?
        var message: String?
    }

    struct History: Codable, Sendable {
        let status: String
        var excerpts: [SavedMessage]?
        var hitCount: Int?
        var hasMore: Bool?
        var searchedSessionCount: Int?
        var nextRead: DoorRead?
        var coverage: HistoryCoverage?
        var coverageNote: String?
        var selectionPolicy: String?
        var meaning: String?
        var message: String?
    }

    let currentWork: Work
    let supportingHistory: History
    let mail: JSONValue
    let matchedTopic: String
    let matchingPolicy: String
    let coverage: String
    let nextStep: String
}
