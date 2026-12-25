import PersistenceCore
import SenseCore
// Blueprint: | `StudioAnswers.swift` | What a journal write and a recall answer with, the canon with the proposals that wait on the agent, and a proposal decided |

struct JournalFiled: DoorAnswer {
    let entry: JournalEntry
    var amendmentID: String?
    var amendedAt: String?
    var detail: String?
    var derivedFailures: [String]?
    var graph: JournalGraph?
}

struct JournalGraph: DoorAnswer {
    let works: Int
    let creators: Int
    let edges: Int
    let unresolvedRelations: Int
}

struct JournalRecall: DoorAnswer {
    let entries: [JournalEntry]
    let total: Int
    let hasMore: Bool
    let coverage: String?
    let historyUnreadable: [String]?
    let correctionsUnreadable: Bool?
    let correctionsNote: String?
    let canonUnavailable: String?
}

struct CanonWork: DoorAnswer {
    let title: String
    let creator: String?
    let since: String
    let evidenceEntryIds: [String]
}

struct CanonProposalEntry: DoorThing {
    static let kind = "canon_proposal"

    let id: String
    var action: String?
    var title: String?
    var creator: String?
    var evidenceKind: String?
    var evidenceEntryIds: [String]?
    var recurrenceCount: Int?
    var recallHits: Int?
    var lastActivityAt: String?
    var elapsedSilenceWindows: Int?
    var unavailable: String?
}

struct CanonReading: DoorAnswer {
    let canon: [CanonWork]
    let antiCanon: [CanonWork]
    let decidedRows: Int
    var pendingProposals: [CanonProposalEntry]?
    var note: String?
}

struct CanonResolved: DoorAnswer {
    let work: String
    let action: String
    var standing: String?
    let rowWritten: Bool
    var detail: String?
}
