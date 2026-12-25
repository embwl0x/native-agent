import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MemoryRecaller.swift` | Disclosure-aware recall projection and delivered-hit credit |

public struct MemoryRecaller: Sendable {
    private let memory: MemoryStore
    public init(memory: MemoryStore = .shared) {
        self.memory = memory
    }
    public func recall(
        _ query: String,
        k: Int,
        persona: String? = nil,
        surface: String? = nil,
        associationsEnabled: Bool
    ) async throws -> [MemoryRecallHit] {
        let request = MemoryV2RecallRequest(
            text: query,
            topK: k,
            persona: persona,
            surface: surface
        )
        let response = try await memory.recall(request, recordingUsage: false)
        guard associationsEnabled else { return response.hits }
        return try await annotatedWithRelatedEntities(response, query: request)
    }

    public func recordServedContextHits(ids: [String]) async {
        guard !ids.isEmpty else { return }
        do {
            try await memory.recordRecallHits(ids: ids)
        } catch {
            FileHandle.standardError.write(
                Data("MemoryV2: context-serve bump failed for \(ids.count) ids: \(error)\n".utf8)
            )
        }
    }

    private func annotatedWithRelatedEntities(
        _ response: MemoryV2RecallResponse,
        query: MemoryV2RecallRequest
    ) async throws -> [MemoryRecallHit] {
        guard let storage = await memory.underlyingStorage() else { throw MemoryV2Error.storageUnavailable }
        guard try MemoryPolicyGate.knowledgeGraphEnabled(dataRoot: storage.dataRoot) else { return response.hits }
        guard !response.hits.isEmpty else { return response.hits }
        let disclosedIDs: Set<String> = Set(
            response.scored.compactMap { scoredRecord in
                guard let classification =
                        MemoryRecordDisclosurePolicy.classify(scoredRecord.record),
                      classification.permits(
                        surface: query.surface, personaID: query.persona
                      ) else { return nil }
                return scoredRecord.record.id
            }
        )
        guard !disclosedIDs.isEmpty else { return response.hits }
        let related: [String: [String]]
        let sqlitePath = storage.path
        let indexer = try KnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
        related = try await indexer.relatedEntityNames(forMemoryIDs: Array(disclosedIDs))
        guard !related.isEmpty else { return response.hits }
        return response.hits.map { hit in
            guard case .object(var extras)? = hit.extras,
                  case .string(let id)? = extras["id"],
                  disclosedIDs.contains(id),
                  let names = related[id], !names.isEmpty else { return hit }
            var annotated = hit
            extras["kg_related"] = .array(names.map { .string($0) })
            annotated.extras = .object(extras)
            return annotated
        }
    }
}
