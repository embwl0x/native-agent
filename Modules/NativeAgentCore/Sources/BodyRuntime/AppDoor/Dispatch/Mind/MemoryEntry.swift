import Foundation
import MindCore
import struct MindCore.MemoryRecord
import PersistenceCore
// Blueprint: | `MemoryEntry.swift` | `MemoryEntry`: a memory as every action that saves, lists, recalls, changes or forgets one answers it, with the roots, dates and sources it carries |

struct MemoryEntry: DoorThing {
    static let kind = "memory"

    struct Dates: Codable, Sendable {
        let validFrom: String?
        let validTo: String?
        let observedAt: String?

        init?(from: String?, to: String?, observed: String?) {
            guard from != nil || to != nil || observed != nil else { return nil }
            validFrom = from
            validTo = to
            observedAt = observed
        }
    }

    struct Origin: Codable, Sendable {
        let author: String?
        let sessionId: String?
        let source: String?
        let surface: String?

        init?(_ value: JSONValue?) {
            guard let fields = value?.objectValue else { return nil }
            author = fields["author"]?.stringValue
            sessionId = fields["session_id"]?.stringValue
            source = fields["source"]?.stringValue
            surface = fields["surface"]?.stringValue
        }
    }

    struct SenseRead: Codable, Sendable {
        let senseId: String
        let version: Int
    }

    let id: String
    var text: String?
    var person: [String]?
    var preview: String?
    var kind: String?
    var provenance: String?
    var history: String?
    var memoryStatus: String?
    var pinned: Bool?
    var changed: Bool?
    var createdAt: String?
    var since: String?
    var roots: [MemoryRootLine]?
    var contextTopics: [String]?
    var ended: String?
    var temporal: Dates?
    var temporalNote: String?
    var replacedBy: String?
    var changesToCurrent: Int?
    var archivedBecause: String?
    var archivedAt: String?
    var closeTo: String?
    var truncated: Bool?
    var fullChars: Int?
    var note: String?
    var readMore: DoorCall?
    var origin: Origin?
    var source: String?
    var senseWarning: String?
    var senseVersions: [SenseRead]?
    var untrustedRemoteData: Bool?
    var peerSources: [String]?
    var agent: String?
    var sourceBoundary: Bool?

    init(id: String, text: String? = nil) {
        self.id = id
        self.text = text
    }

    init(id: String, steered metadata: JSONValue?, trust: MemoryDataProvenance.TrustRead, includeRoots: Bool = false) {
        self.id = id
        if includeRoots { roots = MemoryDataProvenance.rootLines(metadata, trust: trust) }
        else { provenance = MemoryDataProvenance.lead(metadata, trust: trust) }
        let steering = MemoryDataProvenance.fields(in: metadata, trust: trust)
        untrustedRemoteData = steering["untrusted_remote_data"]?.boolValue
        if let sources = steering["peer_sources"]?.arrayValue, !sources.isEmpty {
            peerSources = sources.compactMap(\.stringValue)
        }
        agent = steering["agent"]?.stringValue
        sourceBoundary = steering["source_boundary"]?.boolValue
        guard let fields = metadata?.objectValue else { return }
        senseVersions = fields["sense_versions"]?.arrayValue?.compactMap { row in
            guard let row = row.objectValue, let sense = row["sense_id"]?.stringValue, let version = row["version"]?.exactIntegerValue else { return nil }
            return SenseRead(senseId: sense, version: version)
        }
    }

    init(_ record: MemoryRecord, trust: MemoryDataProvenance.TrustRead, includeRoots: Bool = true, includeText: Bool = false) {
        self.init(id: record.id, steered: record.extras, trust: trust, includeRoots: includeRoots)
        if includeText { text = record.wording }
        person = MemoryPersonNames.read(metadata: record.extras, evidence: record.evidence, text: record.text)
        kind = record.memoryKind
        createdAt = record.createdAt
        senseWarning = MemorySenseProvenance.warning(in: record.extras)
    }

    static func recall(_ id: String) -> DoorCall { DoorCall("memory.recall", ["memory_id": .string(id)]) }
}

struct MemoryListAnswer: DoorAnswer {
    let memories: [MemoryEntry]
    let count: Int
    let total: Int
    let hasMore: Bool
    let remaining: Int
    let offset: Int
    var nextOffset: Int?
    var nextAfterId: String?
    var nextCall: DoorCall?
}

struct RecallAnswer: DoorAnswer {
    var detail: String?
    var hits: [MemoryEntry]?
    var count: Int?
    var total: Int?
    var capped: Bool?
    var hasMore: Bool?
    var readMore: DoorCall?
    var limit: Int?
    var disclosureFilteredCount: Int?
    var id: String?
    var content: String?
    var contentTruncated: Bool?
    var contentSha256: String?
    var offset: Int?
    var nextOffset: Int?
    var unit: String?
    var memory: MemoryEntry?
    var forgotten: Bool?
    var consistencyNote: String?
    var evidence: JSONValue?
    var evidenceTruncated: Bool?
    var evidenceNote: String?
    var ask: String?
    var readOriginal: DoorCall?
}

struct MemorySaved: DoorAnswer {
    struct Correction: Codable, Sendable {
        let correctedId: String
        let applied: Bool
        let pendingAdmission: Bool
        let note: String
    }

    struct Save: Codable, Sendable {
        var layer: String?
        var sinceNote: String?
        var tellerNote: String?
        var personNote: String?
        var vectorPending: String?
        var archived: Bool?
        var correction: Correction?
        var superseded: [String]?
        var supersedesOnceAdmitted: [String]?
        var comesToMindFor: [String]?
        var unsavedContextTopics: [String]?
        var unsavedContextTopicCount: Int?
        var scopeNote: String?
        var kindNote: String?
        var existingAgreements: [MemoryEntry]?
        var existingAgreementsCount: Int?
        var existingAgreementsMore: DoorCall?
        var existingAgreementsError: String?
        var agreementNote: String?
        var possibleMatches: [MemoryEntry]?
        var possibleMatchesError: String?
        var detail: String?
    }

    var memory: MemoryEntry
    var save: Save

    init(memory: MemoryEntry) {
        self.memory = memory
        save = Save()
    }

    init(from decoder: any Decoder) throws {
        memory = try MemoryEntry(from: decoder)
        save = try Save(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
        try memory.encode(to: encoder)
        try save.encode(to: encoder)
    }
}

struct MemoryProposalEntry: DoorThing {
    static let kind = "memory_proposal"

    let id: String
    let text: String
    let kind: String?
    let stagedAt: String
    let closeRejection: String?
    let rejectedAt: String?
    let reason: String?
}

struct MemoryProposalsAnswer: DoorAnswer {
    struct AfterTurn: Codable, Sendable {
        let status: String
        let owedCount: Int?
        let detail: [String]
    }

    let proposals: [MemoryProposalEntry]
    let count: Int
    let total: Int
    let hasMore: Bool
    let afterTurnMemory: AfterTurn
}

struct ProposalDecision: DoorAnswer {
    let decision: String
    let id: String
    let text: String?
}
