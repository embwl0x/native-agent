import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Foundation
import GRDB
// Blueprint: | `KnowledgeGraphMemoryFact.swift` | Canonical fact text, provenance, time and indexing input |

struct KnowledgeGraphMemoryFact {
    let id: String
    let content: String
    let source: String?
    let createdAt: String
    let kind: String
    let tellers: [String]
    let validFrom: String?
    let validTo: String?
    var spellings: [String] = []

    static let eligibleRows = """
        m.status = 'active' AND TRIM(COALESCE(m.content, '')) <> ''
        AND lower(COALESCE(NULLIF(TRIM(m.lifecycle), ''), 'confirmed')) NOT IN \(MemoryLifecycle.recallExcludedSQL)
        AND json_extract(m.metadata_json, '$.\(MemoryStorage.pendingAdmissionKey)') IS NOT 1
        """

    static func query(checkingIndex: Bool = false) -> String {
        """
        SELECT m.id, m.content, m.source, m.created_at, m.metadata_json, m.evidence_json, m.valid_from, m.valid_to
               \(checkingIndex ? ", i.content_hash" : "")
        FROM memories m \(checkingIndex ? "LEFT JOIN kg_memory_index i ON i.memory_id = m.id" : "")
        WHERE \(eligibleRows)
        ORDER BY m.id
        """
    }

    init?(row: Row, at now: Date) throws {
        id = try row.decode(forColumn: "id")
        validFrom = try row.decode(forColumn: "valid_from")
        validTo = try row.decode(forColumn: "valid_to")
        try MemoryStorage.validateTemporalEvidence(id: id, validFrom: validFrom, validTo: validTo, observedAt: nil)
        guard MemoryRecallScoring.hasStarted(validFrom: validFrom, at: now),
              MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: validTo, at: now) else { return nil }
        content = try row.decode(String.self, forColumn: "content").trimmingCharacters(in: .whitespacesAndNewlines)
        source = try row.decode(forColumn: "source")
        createdAt = try row.decode(String?.self, forColumn: "created_at") ?? ""
        let raw = try row.decode(String?.self, forColumn: "metadata_json")
        let metadata = try raw.map { try JSONValue.parse(Data($0.utf8)) }
        kind = metadata?.objectValue?["kind"]?.trimmedString ?? "fact"
        if case .held(let roots) = MemoryRoot.reading(metadata) {
            tellers = Set(roots.filter { $0.how == .told && $0.through.isEmpty }.compactMap { $0.by?.lowercased() }).sorted()
        } else {
            tellers = []
        }
        if metadata?.objectValue?[MemoryPersonNames.key] != nil {
            let evidence = try MemoryStorage.decodeMetadata(row.decode(forColumn: "evidence_json"))
            spellings = MemoryPersonNames.read(metadata: metadata, evidence: evidence, text: content) ?? []
        }
    }
}
