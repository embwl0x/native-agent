import PersistenceCore
// Blueprint: | `AbilityAnswers.swift` | The ability every ability action answers and takes: its row, the whole reading of one version, the list and what a change came to |

struct AbilityEntry: DoorThing {
    static let kind = "ability"

    let id: String
    let kind: String?
    let version: JSONValue?
    let name: String?
    let description: String?
    let status: String?
    let unavailableReason: String?
    let runCounts: JSONValue?
    let lastRunAt: String?
    let nextCall: ActionCall?

    init(_ row: [String: JSONValue], lastRunAt: String?, nextCall: ActionCall?) {
        id = row["id"]?.stringValue ?? ""
        kind = row["kind"]?.stringValue
        version = row["version"] == .null ? nil : row["version"]
        name = row["name"]?.stringValue
        description = row["description"]?.stringValue
        status = row["status"]?.stringValue
        unavailableReason = row["unavailableReason"]?.stringValue
        runCounts = row["run_counts"]
        self.lastRunAt = lastRunAt
        self.nextCall = nextCall
    }
}

struct AbilityList: DoorAnswer {
    let abilities: [AbilityEntry]
    let count: Int
    let total: Int
    let offset: Int
    let hasMore: Bool
    var nextOffset: Int?
    var nextCall: ActionCall?
    var kindTotals: [String: Int]?
    var stateTotals: [String: Int]?
    var stateTotalsScope: String?
    var pendingIds: [String]?
    var notRunForAMonth: JSONValue?
    var notRunForAMonthError: String?
}

struct AbilityReading: DoorAnswer {
    struct Declares: Codable, Sendable {
        let params: JSONValue?
        let inputSchema: JSONValue?
        let actions: [String]?
        let reach: JSONValue?
        let wake: JSONValue?
        let face: JSONValue?
        let resident: Bool?
        let mode: String?
        let answers: JSONValue?
    }

    struct Versions: Codable, Sendable {
        let current: JSONValue?
        let waiting: String?
        let previous: JSONValue?
        let lastClean: String?
        let waitingValidation: String?
    }

    struct Source: Codable, Sendable {
        let version: String?
        let code: String
        let offset: Int?
        let totalChars: Int?
        let nextCall: JSONValue?
    }

    struct Step: Codable, Sendable {
        let step: String?
        let label: String?
        let guidance: String?
        let lines: String?
        let source: String?
        let status: String?
        let reason: String?
        let detail: String?
    }

    struct Trial: Codable, Sendable {
        let version: String
        let kept: String
        let opened: String
        let goBack: ActionCall?
        let missing: String?
    }

    struct Wake: Codable, Sendable {
        let wake: String?
        let at: String?
    }

    struct Converted: Codable, Sendable {
        let version: String
        let converts: JSONValue?
    }

    let id: String
    let kind: String
    let version: JSONValue?
    let name: String
    let description: String?
    let abilityStatus: String?
    let unavailableReason: String?
    let source: Source?
    let guidance: String?
    let declares: Declares?
    let versions: Versions?
    let run: ActionCall?
    let step: Step?
    let triggers: JSONValue?
    let origin: JSONValue?
    let overrides: String?
    let disabledBy: String?
    let disabledReason: String?
    let validationEvidence: JSONValue?
    let candidateValidationEvidence: JSONValue?
    let learned: JSONValue?
    let runCounts: JSONValue?
    let nextWakes: [Wake]?
    let nextWakesError: String?
    let unaskedWakes: JSONValue?
    let unaskedWakesError: String?
    let lastRunOrigin: String?
    let openTrial: Trial?
    let convertedVersions: [Converted]?
    let trial: JSONValue?
    let trialError: String?
    let revise: JSONValue?
    let yours: JSONValue?
    let weighs: JSONValue?
    let analysisError: String?
    let why: String?
    let ran: JSONValue?
    let function: JSONValue?
    let observations: [JSONValue]?
    let verbLinks: JSONValue?
    let verbLinksError: String?
    let requestedVersion: String?
    let nearestIds: [String]?
}

struct AbilityChange: DoorAnswer {
    struct PutAway: Codable, Sendable {
        let id: String
        let status: String?
        let detail: String?
        let reason: String?
        let bringBack: JSONValue?
    }

    struct Rehearsal: Codable, Sendable {
        let status: String
        let difference: String?
    }

    struct Timing: Codable, Sendable {
        let writeMs: Double?
        let validateMs: Double?
        let proofMs: Double?
    }

    let id: String?
    let name: String?
    let abilityStatus: String?
    let stateBefore: String?
    let candidateDigest: String?
    let version: String?
    let previous: String?
    let run: String?
    let actions: [String]?
    let warnings: [String]?
    let trial: JSONValue?
    let superseded: JSONValue?
    let accountingError: String?
    let rehearsal: Rehearsal?
    let comparison: JSONValue?
    let disabledBy: String?
    let nextWakes: JSONValue?
    let nextWakesError: String?
    let notOnClock: JSONValue?
    let fileWatches: JSONValue?
    let abilities: [PutAway]?
    let setAside: String?
    let weighs: JSONValue?
    let yours: JSONValue?
    let revise: JSONValue?
    let descriptionNote: String?
    let whyNote: String?
    let why: String?
    let repairs: [JSONValue]?
    let wouldRepairs: [JSONValue]?
    let timing: Timing?
    let wouldAdmit: String?
    let needsOwner: Bool?
    let decidedRow: String?
    let decisionsOnRow: Int?
}

struct AbilityRehearsal: DoorAnswer {
    let id: String
    let name: String?
    let candidateDigest: String?
    let warnings: [String]?
    let validationEvidence: JSONValue?
    let capture: JSONValue?
    let rehearsal: String?
    let inputSchema: JSONValue?
}
