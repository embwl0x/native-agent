import PersistenceCore
import SenseCore
// Blueprint: | `TraceAnswers.swift` | What reading the agent's own record answers: an event, a dispatch receipt as one line, a page of either with what it covers, and the kept calls of one action |

struct TraceRow: Sendable {
    let id: String?
    let turnID: String
    let sessionID: String?
    let at: String?
    let line, kind, title, status: String
    let surface: String?
    let payloadKeys: [String]
    let receipt: JSONValue?
    let payload: [String: JSONValue]?
    let payloadTruncated: Bool?
    var readRef: String?
}

protocol TraceTold: DoorAnswer {
    init(_ row: TraceRow)
}

struct TraceReceipt: DoorThing, TraceTold {
    static let kind = "receipt"

    let id: String?
    let line: String
    let turnID: String
    let sessionID: String?
    let payload: [String: JSONValue]?
    let payloadTruncated: Bool?
    let readRef: String?

    init(_ row: TraceRow) {
        id = row.id
        line = row.line
        turnID = row.turnID
        sessionID = row.sessionID
        payload = row.payload
        payloadTruncated = row.payloadTruncated
        readRef = row.readRef
    }
}

struct TraceEntry: TraceTold {
    let kind: String
    let title: String
    let status: String
    let createdAt: String?
    let id: String?
    let turnID: String
    let sessionID: String?
    let surface: String?
    let payloadKeys: [String]
    let receipt: JSONValue?
    let payload: [String: JSONValue]?
    let payloadTruncated: Bool?
    let readRef: String?

    init(_ row: TraceRow) {
        kind = row.kind
        title = row.title
        status = row.status
        createdAt = row.at
        id = row.id
        turnID = row.turnID
        sessionID = row.sessionID
        surface = row.surface
        payloadKeys = row.payloadKeys
        receipt = row.receipt
        payload = row.payload
        payloadTruncated = row.payloadTruncated
        readRef = row.readRef
    }
}

struct TraceCoverage: Codable, Sendable {
    let complete: Bool
    let note: String?
}

struct TraceEmptied: Codable, Sendable {
    let filter: String
    let matchesWithoutIt: Int?
    let note: String?
}

struct TracePage<Row: TraceTold>: DoorAnswer {
    var traces: [Row] = []
    var count = 0
    var offset = 0
    var matchedCount: Int?
    var hasMore = false
    var nextCall: DoorCall?
    var coverage = TraceCoverage(complete: false, note: nil)
    var detail: String?
    var emptiedBy: [TraceEmptied]?
    var scope: String
    var sessionID: String?
    var completedTurnIds: [String]?
    var orderNote: String?
    var effectsNote: String?
    var leftOut: String?
    var lives: [LifeEntry]?
    var livesNote: String?
    var readRefNote: String?
    var scanTruncated: Bool
    var unreadableRows: Int
    var scannedCount: Int
}

struct TraceCalls: DoorAnswer {
    let calls: [KeptCall]
    let action: String
    let hasMore: Bool
    let nextCall: DoorCall?
    let why: String?
}
