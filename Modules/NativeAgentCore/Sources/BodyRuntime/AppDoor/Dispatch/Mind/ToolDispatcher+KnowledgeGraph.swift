import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import ProviderRouting
import MacNerves
import SenseCore
// Blueprint: | `ToolDispatcher+KnowledgeGraph.swift` | `ToolDispatcher`, `impl_search_kg`, `kgSeenDate`; partial search preserves causes |


extension ToolDispatcher {
    func impl_search_kg(input: SearchKGArgs, surface: String) async throws -> JSONValue {
        let openID = (input.entityID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let query = input.query.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let limit = min(100, max(1, input.limit ?? 10))
        let types = Set((input.type ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
        let since = input.since?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sinceDays: Int?
        switch since {
        case nil: sinceDays = nil
        case "day": sinceDays = 1
        case "week": sinceDays = 7
        case "month": sinceDays = 30
        default:
            throw AutonomyGateError.toolDenied(reason: "search_kg 'since' must be day, week or month.")
        }
        let now = Date()
        let cutoff = sinceDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        if let failure = MemoryPolicyGate.knowledgeGraphFailure(dataRoot: dataRoot) {
            return ChatToolOutcome.failure(error: failure, tool: "search_kg")
        }
        let reader = KnowledgeGraphReader(graphPath: knowledgeGraphPath)
        if query == nil, openID == nil, types.isEmpty, cutoff == nil {
            return try await reader.overviewChecked(limit: limit, surface: surface)
        }
        let passesFilters: @Sendable (JSONValue) -> Bool = { ent in
            guard case .object(let o) = ent else { return false }
            if !types.isEmpty {
                guard case .string(let type)? = o["type"], types.contains(type.lowercased()) else { return false }
            }
            if let cutoff {
                guard let seen = Self.kgSeenDate(o), seen >= cutoff, seen <= now else { return false }
            }
            return true
        }
        if openID == nil, query == nil {
            return try await reader.filteredEntitiesChecked(limit: limit, surface: surface, matching: passesFilters)
        }
        if let openID {
            guard case .found(.object(let found)) = try await reader.entityChecked(id: openID, surface: surface),
                  let entity = found["entity"] else {
                return .object([
                    "status": .string("failed"),
                    "reason": .string("No available entity with that id. Search with query first and use an id from its results."),
                ])
            }
            func entityRow(_ e: JSONValue) -> JSONValue {
                guard case .object(let o) = e else { return .null }
                let fields: Set<String> = ["id", "name", "type", "summary", "first_seen", "last_seen", "mention_count"]
                return .object(o.filter { fields.contains($0.key) })
            }
            guard case .array(let rawEdges)? = found["edges"],
                  case .object(let neighbors)? = found["neighbors"] else {
                throw KnowledgeGraphReadError.malformedEnvelope("entity read did not contain edges and neighbors")
            }
            let edges = try rawEdges.map { raw -> (from: String, to: String, kind: String, mentions: Int) in
                guard case .object(let o) = raw,
                      case .string(let from)? = o["from"], case .string(let to)? = o["to"],
                      case .string(let kind)? = o["kind"] ?? o["type"] else {
                    throw KnowledgeGraphReadError.malformedEnvelope("edge needs string endpoints and a kind")
                }
                let mentions = o["mention_count"]?.intForGraph ?? 0
                return (from, to, kind, mentions)
            }.sorted { $0.mentions > $1.mentions }
            let shown = edges.prefix(limit)
            var neighborIDs = Set(shown.flatMap { [$0.from, $0.to] })
            neighborIDs.remove(openID)
            var allNeighborIDs = Set(edges.flatMap { [$0.from, $0.to] })
            allNeighborIDs.remove(openID)
            return .object([
                "status": .string("ok"),
                "entity": entityRow(entity),
                "edges": .array(shown.map { .object(["from": .string($0.from), "to": .string($0.to), "kind": .string($0.kind)]) }),
                "neighbors": .array(neighborIDs.sorted().compactMap { neighbors[$0].map(entityRow) }),
                "total_edges": .int(Int64(edges.count)),
                "neighbors_total": .int(Int64(allNeighborIDs.filter { neighbors[$0] != nil }.count)),
            ])
        }
        guard let query else { throw KnowledgeGraphReadError.malformedEnvelope("graph query is missing") }
        let result = try await reader.searchChecked(q: query, surface: surface, now: now)
        guard case .object(let obj) = result,
              case .array(let results)? = obj["results"]
        else {
            throw KnowledgeGraphReadError.malformedEnvelope(
                "search_kg did not receive a results array"
            )
        }
        var order: [String] = []
        var entities: [String: JSONValue] = [:]
        var fused: [String: Double] = [:]
        var via: [String: [String]] = [:]
        let textMatches = results.filter(passesFilters)
        var capped = textMatches.count > limit * 3 ? ["text"] : [String]()
        for (rank, ent) in textMatches.prefix(limit * 3).enumerated() {
            guard let id = ent.objectValue?["id"]?.stringValue else { continue }
            if entities[id] == nil { order.append(id); entities[id] = ent }
            let lanes = id.hasPrefix("memfact_") ? 1.0 : 2.0
            fused[id, default: 0] += lanes / (60.0 + Double(rank))
            via[id, default: []].append("text")
        }
        var meaningSearch = "ok"
        var meaningSearchError: String?
        do {
            let response = try await memoryV2.recall(MemoryV2RecallRequest(
                text: query,
                topK: limit * 2,
                persona: nil,
                surface: surface
            ))
            if response.capped || response.hasMore || response.scored.count >= limit * 2 { capped.append("meaning") }
            var missing = Set<String>()
            let missingIDs = response.scored.map { KnowledgeGraphIndexer.memoryFactEntityID(for: $0.record.id) }
                .filter { entities[$0] == nil && missing.insert($0).inserted }
            let recalledEntities = try await reader.entitiesChecked(ids: missingIDs, surface: surface)
            for (rank, scored) in response.scored.enumerated() {
                let nodeID = KnowledgeGraphIndexer.memoryFactEntityID(for: scored.record.id)
                if entities[nodeID] == nil {
                    guard let ent = recalledEntities[nodeID], passesFilters(ent) else { continue }
                    order.append(nodeID); entities[nodeID] = ent
                }
                fused[nodeID, default: 0] += 1.0 / (60.0 + Double(rank))
                via[nodeID, default: []].append("meaning")
            }
        } catch {
            meaningSearch = "unavailable"
            meaningSearchError = error.localizedDescription
        }
        let ranked = order.sorted { (fused[$0] ?? 0) > (fused[$1] ?? 0) }.prefix(limit)
        let shown: [JSONValue] = ranked.compactMap { id in
            guard case .object(var o)? = entities[id] else { return nil }
            o["matched_by"] = .array((via[id] ?? []).map { .string($0) })
            return .object(o)
        }
        var answer: [String: JSONValue] = ["status": .string(meaningSearchError == nil ? "ok" : "partial"),
            "results": .array(shown), "meaning_search": .string(meaningSearch), "has_more": .bool(order.count > limit),
            "coverage": .object(["complete": .bool(capped.isEmpty && meaningSearchError == nil),
                                 "capped_lanes": .array(capped.map(JSONValue.string))])]
        if let meaningSearchError { answer["meaning_search_error"] = .string(meaningSearchError) }
        return .object(answer)
    }

    static func kgSeenDate(_ entity: [String: JSONValue]) -> Date? {
        let stamp = entity["last_seen"]?.stringValue
        return stamp.flatMap(KnowledgeGraphStore.graphSeenDate)
    }
}
