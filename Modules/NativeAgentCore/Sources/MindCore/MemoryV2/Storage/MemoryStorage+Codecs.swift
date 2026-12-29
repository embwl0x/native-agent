import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Codecs.swift` | Memory and proposal row codecs, validated roots and temporal evidence, embeddings and content hashes |

extension MemoryStorage {
    static func validateTemporalEvidence(_ memory: StoredMemory) throws {
        try validateTemporalEvidence(id: memory.id, validFrom: memory.validFrom,
            validTo: memory.validTo, observedAt: memory.observedAt)
    }

    struct Validity {
        let start: Date?
        let end: Date?

        func contains(_ date: Date) -> Bool {
            start.map { $0 <= date } != false && end.map { $0 > date } != false
        }
    }

    @discardableResult
    static func validateTemporalEvidence(id: String, validFrom: String?, validTo: String?, observedAt: String?) throws -> Validity {
        func parsed(_ label: String, _ value: String?) throws -> Date? {
            guard let value else { return nil }
            guard let date = MemoryRecallScoring.parseTimestamp(value) else {
                throw MemoryStorageError.invalidTemporalEvidence("Memory \(id): \(label) is not ISO-8601")
            }
            return date
        }
        let validFrom = try parsed("valid_from", validFrom)
        let validTo = try parsed("valid_to", validTo)
        _ = try parsed("observed_at", observedAt)
        if let validFrom, let validTo, validTo < validFrom {
            throw MemoryStorageError.invalidTemporalEvidence("valid_to precedes valid_from")
        }
        return Validity(start: validFrom, end: validTo)
    }

    public static func contentHash(_ s: String) -> String {
        let normalized = s.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256Hex.of(Data(normalized.utf8))
    }

    static func encodeEmbedding(_ e: [Float]?) -> Data? {
        e?.withUnsafeBytes { unsafe Data($0) }
    }

    static func decodeEmbedding(_ data: Data?) -> [Float]? { data.flatMap { VectorMath.saved($0) } }

    static func encodeMetadata(_ m: JSONValue?) throws -> String? {
        guard let m else { return nil }
        let enc = JSONEncoder()
        return String(decoding: try enc.encode(m), as: UTF8.self)
    }

    static func decodeMetadata(_ s: String?) throws -> JSONValue? {
        guard let s else { return nil }
        return try JSONDecoder().decode(JSONValue.self, from: Data(s.utf8))
    }

    static func decodeMemory(_ row: Row) throws -> StoredMemory {
        var memory = try decodeMemoryProjection(row)
        memory.embedding = try decodeEmbedding(row.decode(forColumn: "embedding"))
        memory.embeddingEpoch = try row.decode(forColumn: "embedding_epoch")
        memory.lastUsedAt = try row.decode(forColumn: "last_used_at")
        return memory
    }

    static let memoryListingColumns = "id, persona_id, created_at, status, lifecycle, metadata_json, valid_from, valid_to"
    static let memoryDetailColumns = "content, source, confidence, updated_at, observed_at, evidence_json"
    static let memoryProjectionColumns = memoryListingColumns + ", " + memoryDetailColumns

    static func decodeMemoryListing(_ row: Row) throws -> StoredMemory {
        try StoredMemory(
            id: row.decode(forColumn: "id"), content: "",
            personaId: row.decode(forColumn: "persona_id"),
            createdAt: row.decode(forColumn: "created_at"),
            status: row.decode(forColumn: "status"),
            lifecycle: row.decode(forColumn: "lifecycle") ?? MemoryLifecycle.confirmed,
            validFrom: row.decode(forColumn: "valid_from"),
            validTo: row.decode(forColumn: "valid_to"),
            metadata: Self.decodeMetadata(row.decode(forColumn: "metadata_json"))
        )
    }

    static func decodeMemoryProjection(_ row: Row) throws -> StoredMemory {
        try decodeMemoryWithRoots(row).memory
    }

    static func decodeMemoryWithRoots(_ row: Row) throws -> (memory: StoredMemory, roots: [MemoryRoot]) {
        try decodeMemoryWithRoots(row, listing: decodeMemoryListing(row))
    }

    static func decodeMemoryWithRoots(_ row: Row, listing: StoredMemory) throws -> (memory: StoredMemory, roots: [MemoryRoot]) {
        var memory = listing
        memory.content = try row.decode(forColumn: "content")
        memory.source = try row.decode(forColumn: "source")
        memory.confidence = try row.decode(forColumn: "confidence") ?? 1.0
        memory.updatedAt = try row.decode(String?.self, forColumn: "updated_at") ?? memory.createdAt
        memory.observedAt = try row.decode(forColumn: "observed_at")
        memory.evidence = try decodeMetadata(row.decode(forColumn: "evidence_json"))
        do { try validateTemporalEvidence(memory) }
        catch { throw MemoryStorageError.databaseUnavailable("""
            Memory \(memory.id) has unreadable temporal evidence: \(error.localizedDescription). Repair the saved row before recall.
            """) }
        return (memory, try requireRoots(memory.metadata, of: "Memory \(memory.id)"))
    }

    static func requireRoots(_ metadata: JSONValue?, of row: String) throws -> [MemoryRoot] {
        do { return try MemoryRoot.roots(in: metadata) }
        catch { throw MemoryStorageError.databaseUnavailable("\(row) has unreadable roots: \(error.localizedDescription). Repair the saved row.") }
    }

    static func decodeProposal(_ row: Row) throws -> StoredProposal {
        var proposal = try decodeProposalProjection(row)
        proposal.embedding = try decodeEmbedding(row.decode(forColumn: "embedding"))
        proposal.embeddingEpoch = try row.decode(forColumn: "embedding_epoch")
        return proposal
    }

    static let proposalProjectionColumns = """
        id, content, persona_id, source, staged_at, status, resolved_at, rejection_reason, metadata_json
        """

    static func decodeProposalProjection(_ row: Row) throws -> StoredProposal {
        let proposal = try StoredProposal(
            id: row.decode(forColumn: "id"),
            content: row.decode(forColumn: "content"),
            personaId: row.decode(forColumn: "persona_id"),
            source: row.decode(forColumn: "source"),
            stagedAt: row.decode(forColumn: "staged_at"),
            status: row.decode(forColumn: "status"),
            resolvedAt: row.decode(forColumn: "resolved_at"),
            rejectionReason: row.decode(forColumn: "rejection_reason"),
            metadata: decodeMetadata(row.decode(forColumn: "metadata_json"))
        )
        _ = try requireRoots(proposal.metadata, of: "Proposal \(proposal.id)")
        return proposal
    }
}
