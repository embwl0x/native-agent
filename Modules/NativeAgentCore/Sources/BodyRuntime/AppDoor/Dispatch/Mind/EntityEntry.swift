import PersistenceCore
// Blueprint: | `EntityEntry.swift` | `EntityEntry`: one entity of the knowledge graph; `GraphAnswer`: the overview, a search or one entity with its edges, as `graph.search` answers |

struct EntityEntry: DoorThing {
    static let kind = "entity"

    let id: String
    let name: String?
    let type: String?
    let summary: String?
    let aliases: [String]?
    let mentionCount: Int?
    let firstSeen: String?
    let lastSeen: String?
    let memoryId: String?
    let factKind: String?
    let contactId: String?
    let provenance: String?
    var matchedBy: [String]?

    init?(_ stored: JSONValue?) {
        guard let fields = stored?.objectValue, let id = fields["id"]?.stringValue else { return nil }
        self.id = id
        name = fields["name"]?.stringValue
        type = fields["type"]?.stringValue
        summary = fields["summary"]?.stringValue
        aliases = fields["aliases"]?.arrayValue?.compactMap(\.stringValue)
        mentionCount = fields["mention_count"]?.exactIntegerValue
        firstSeen = fields["first_seen"]?.stringValue
        lastSeen = fields["last_seen"]?.stringValue
        memoryId = fields["memory_id"]?.stringValue
        factKind = fields["fact_kind"]?.stringValue
        contactId = fields["contact_id"]?.stringValue
        provenance = fields["provenance"]?.stringValue
    }
}

struct GraphAnswer: DoorAnswer {
    struct Edge: Codable, Sendable {
        let from: String
        let to: String
        let kind: String
    }

    struct KindCount: Codable, Sendable {
        let type: String
        let count: Int
    }

    struct Coverage: Codable, Sendable {
        let complete: Bool
        let cappedLanes: [String]
    }

    var results: [EntityEntry]?
    var resultsHasMore: Bool?
    var resultsTotal: Int?
    var entityKinds: [KindCount]?
    var entity: EntityEntry?
    var edges: [Edge]?
    var edgesTotal: Int?
    var neighbors: [EntityEntry]?
    var neighborsTotal: Int?
    var coverage: Coverage?
    var meaningSearch: String?
    var meaningSearchError: String?
    var detail: String?

    static func told(_ browsed: JSONValue) throws -> JSONValue {
        let fields = browsed.objectValue ?? [:]
        return try GraphAnswer(results: (fields["results"]?.arrayValue ?? []).compactMap { EntityEntry($0) },
            resultsHasMore: fields["results_has_more"]?.boolValue, resultsTotal: fields["results_total"]?.exactIntegerValue,
            entityKinds: fields["entity_kinds"]?.arrayValue?.compactMap { row in
                guard let type = row.objectValue?["type"]?.stringValue, let count = row.objectValue?["count"]?.exactIntegerValue else { return nil }
                return KindCount(type: type, count: count)
            }, detail: fields["reason"]?.stringValue).answer(status: fields["status"]?.stringValue ?? "ok")
    }
}
