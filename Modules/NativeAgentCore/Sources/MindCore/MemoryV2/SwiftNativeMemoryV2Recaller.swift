import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `SwiftNativeMemoryV2Recaller.swift` | Disclosure-aware recall projection and delivered-hit credit |

public struct SwiftNativeMemoryV2Recaller: Sendable {
    private let memory: SwiftNativeMemoryV2
    public init(memory: SwiftNativeMemoryV2 = .shared) {
        self.memory = memory
    }
    /// A failed recall remains owed until its owner supplies a successful reading.
    public func recallRepairRequired(for _: Error) async -> Bool { true }
    /// Retrieve without credit; the accepted context credits only delivered IDs.
    public func recall(
        _ query: String,
        k: Int,
        persona: String? = nil,
        surface: String? = nil
    ) async throws -> [MemoryRecallHit] {
        let request = MemoryV2RecallRequest(
            text: query,
            topK: k,
            persona: persona,
            surface: surface
        )
        let response = try await memory.recall(request, recordingUsage: false)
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

    /// Seed graph enrichment only with disclosed hits under this owner; bind entities through each hit's exact memory ID so related names retain source
    /// disclosure.
    private func annotatedWithRelatedEntities(
        _ response: MemoryV2RecallResponse,
        query: MemoryV2RecallRequest
    ) async throws -> [MemoryRecallHit] {
        // Read graph policy on each recall; disabled production also withholds graph enrichment.
        guard try MemoryPolicyGate.knowledgeGraphEnabled() else { return response.hits }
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
        guard let storage = await memory.underlyingStorage() else { throw MemoryV2Error.storageUnavailable }
        let related: [String: [String]]
        let sqlitePath = storage.path
        let indexer = try SwiftNativeKnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
        related = try await indexer.relatedEntityNames(forMemoryIDs: Array(disclosedIDs))
        guard !related.isEmpty else { return response.hits }
        return response.hits.map { hit in
            // Use recall's extras ID as the sole link back to the canonical memory.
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
