import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Foundation
import GRDB
// Blueprint: | `KnowledgeGraphMemoryFact.swift` | Canonical fact text, provenance, time and indexing input |

public struct KnowledgeGraphMemoryFact: Sendable, Equatable {
    public var id: String
    public var content: String
    public var source: String?
    public var status: String
    public var createdAt: String
    public var updatedAt: String
    public var metadata: JSONValue?
    public var validFrom: String?
    public var validTo: String?

    public init(
        id: String,
        content: String,
        source: String? = nil,
        status: String = "active",
        createdAt: String,
        updatedAt: String,
        metadata: JSONValue? = nil,
        validFrom: String? = nil,
        validTo: String? = nil
    ) {
        self.id = id
        self.content = content
        self.source = source
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.metadata = metadata
        self.validFrom = validFrom
        self.validTo = validTo
    }

    static func isTemporallyEligible(id: String, validFrom: String?, validTo: String?, at now: Date) throws -> Bool {
        try MemoryStorage.validateTemporalEvidence(id: id, validFrom: validFrom, validTo: validTo, observedAt: nil)
        return MemoryRecallScoring.hasStarted(validFrom: validFrom, at: now)
            && MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: validTo, at: now)
    }

    init?(row: Row, at now: Date) throws {
        let id = try row.decode(String.self, forColumn: "id")
        let validFrom = try row.decode(String?.self, forColumn: "valid_from")
        let validTo = try row.decode(String?.self, forColumn: "valid_to")
        guard try Self.isTemporallyEligible(id: id, validFrom: validFrom, validTo: validTo, at: now) else { return nil }
        let metadata = try row.decode(String?.self, forColumn: "metadata_json")
        self.init(
            id: id,
            content: try row.decode(String.self, forColumn: "content"),
            source: try row.decode(String?.self, forColumn: "source"),
            status: try row.decode(String?.self, forColumn: "status") ?? "active",
            createdAt: try row.decode(String?.self, forColumn: "created_at") ?? "",
            updatedAt: try row.decode(String?.self, forColumn: "updated_at") ?? "",
            metadata: try metadata.map { try JSONValue.parse(Data($0.utf8)) },
            validFrom: validFrom, validTo: validTo
        )
    }
}
