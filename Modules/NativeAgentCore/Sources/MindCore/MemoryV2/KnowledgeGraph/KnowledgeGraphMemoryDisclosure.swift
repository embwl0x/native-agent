import Foundation
import PersistenceCore
// Blueprint: | `KnowledgeGraphMemoryDisclosure.swift` | `KnowledgeGraphMemoryDisclosure`: source-backed audience checks |

public struct KnowledgeGraphMemoryDisclosure: Sendable {
    private let memoryIDs: Set<String>
    private let factIDs: Set<String>

    public init(records: [MemoryRecord], surface: String, personaID: String? = nil, at now: Date = Date()) {
        memoryIDs = Set(records.filter {
            MemoryRecordDisclosurePolicy.classify($0, at: now)?
                .permits(surface: surface, personaID: personaID) == true
        }.map(\.id))
        factIDs = Set(memoryIDs.map(KnowledgeGraphIndexer.memoryFactEntityID))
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
