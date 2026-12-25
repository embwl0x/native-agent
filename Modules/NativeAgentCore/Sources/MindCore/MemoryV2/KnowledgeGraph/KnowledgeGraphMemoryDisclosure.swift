import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `KnowledgeGraphMemoryDisclosure.swift` | `KnowledgeGraphMemoryDisclosure`: source-backed audience checks |

public struct KnowledgeGraphMemoryDisclosure: Sendable {
    private let memoryIDs: Set<String>
    private let factIDs: Set<String>
    private let people: [String: (names: [String], provenance: String)]

    init(_ db: Database, surface: String, personaID: String? = nil) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT \(MemoryStorage.memoryProjectionColumns) FROM memories m WHERE \(KnowledgeGraphMemoryFact.eligibleRows)
            """)
        let now = Date()
        var ids = Set<String>()
        var people: [String: (names: [String], provenance: String)] = [:]
        while let row = try rows.next() {
            let memory = try MemoryStorage.decodeMemoryProjection(row)
            guard MemoryRecallScoring.hasStarted(validFrom: memory.validFrom, at: now),
                  MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: memory), at: now)?
                    .permits(surface: surface, personaID: personaID) == true else { continue }
            ids.insert(memory.id)
            if let names = MemoryPersonNames.read(metadata: memory.metadata, evidence: memory.evidence, text: memory.content),
               names.count > 1 {
                let checked = memory.evidence?.objectValue?["speaker"] == .string("self")
                people[memory.id] = (names, checked ? "verified by me" : "told by the user")
            }
        }
        self.people = people
        memoryIDs = ids
        factIDs = Set(ids.lazy.map(KnowledgeGraphIndexer.memoryFactEntityID))
    }

    func disclosed(_ value: JSONValue) -> JSONValue? {
        guard permits(value), case .object(var fields) = value else { return nil }
        if let id = fields["last_memory_id"]?.stringValue, let person = people[id],
           fields["id"]?.stringValue?.hasPrefix(KnowledgeGraphIndexer.memoryPersonIDPrefix) == true {
            fields["memory_id"] = .string(id)
            fields["provenance"] = .string(person.provenance)
        }
        return .object(fields)
    }

    public func permits(_ value: JSONValue) -> Bool {
        guard case .object(let object) = value else { return false }
        var hasMemorySource = false
        for key in ["memory_id", "last_memory_id"] {
            if let source = object[key], source != .null {
                hasMemorySource = true
                guard case .string(let id) = source, memoryIDs.contains(id) else { return false }
            }
        }
        if object["id"]?.stringValue?.hasPrefix(KnowledgeGraphIndexer.memoryPersonIDPrefix) == true {
            guard let id = object["last_memory_id"]?.stringValue, let person = people[id] else { return false }
            return object["name"]?.stringValue == person.names.first
                && object["aliases"] == .array(person.names.dropFirst().map(JSONValue.string))
        }
        if case .string(let id)? = object["id"], id.hasPrefix("memfact_") {
            return factIDs.contains(id)
        }
        if object["id"]?.stringValue != nil,
           object["type"]?.stringValue == "person",
           object["role"]?.stringValue == "primary_user" {
            return true
        }
        if object["indexer"]?.stringValue == KnowledgeGraphIndexer.indexVersion
            || object[KnowledgeGraphIndexer.createdByKey]?.stringValue == KnowledgeGraphIndexer.indexVersion {
            return hasMemorySource
        }
        return true
    }
}
