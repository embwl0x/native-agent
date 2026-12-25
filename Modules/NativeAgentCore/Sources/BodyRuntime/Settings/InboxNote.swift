import PersistenceCore
// Blueprint: | `InboxNote.swift` | `InboxNote`: a note in the Inbox as it is listed and read; `InboxSettled` and `InboxActed`: what putting notes away and acting on one answer |

struct InboxNote: DoorThing {
    static let kind = "inbox_note"

    let id: String
    let title: String
    let source: String
    let severity: String
    let status: String
    let createdAt: String
    let lane: String
    let needsYou: Bool
    let actions: [String]
    var summary: String?
    var detail: String?
    var readAt: String?
    var approvalId: String?
    var files: [String]?
    var proposalReview: String?
    var proposalReviewUnavailable: String?
}

struct InboxSettled: DoorAnswer {
    struct Row: Codable, Sendable {
        let id: String
        let was: String
        var now: String?
        var verification: String?
    }

    struct Settled: Codable, Sendable {
        let id: String
        let status: String
    }

    var detail: String?
    var done: [Row]
    var skippedAlreadySettled: [Settled]
    var verification: String
    var unobservedIds: [String]?
    var readbackError: String?
}

struct InboxActed: DoorAnswer {
    let id: String
    let detail: String
    var action: String?
    var approvalId: String?
    var verification: String?
}
