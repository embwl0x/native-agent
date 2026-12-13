import Foundation
import PersistenceCore

// Blueprint: | `KnowledgeGraphMaintenanceActions.swift` | `KnowledgeGraphMaintenanceActions`: exact-reviewed-set orphan removal |

public struct KnowledgeGraphMaintenanceActions: Sendable {
    public enum ApplyResult: Sendable, Equatable {
        case applied(KnowledgeGraphGCReport)
        case previewDiverged(currentCandidates: [KnowledgeGraphGCCandidate])
    }
    public let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func previewOrphanSweep() async throws -> KnowledgeGraphGCReport {
        let indexer = try await liveIndexer()
        return try await indexer.collectGarbage(apply: false)
    }

    public func applyOrphanSweep(expectedCandidateIDs: Set<String>) async throws -> ApplyResult {
        let indexer = try await liveIndexer()
        let applied = try await indexer.collectGarbage(
            apply: true,
            expectedCandidateIDs: expectedCandidateIDs
        )
        if applied.candidateSetDiverged {
            return .previewDiverged(currentCandidates: applied.candidates)
        }
        return .applied(applied)
    }

    private func liveIndexer() async throws -> KnowledgeGraphIndexer {
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        return try KnowledgeGraphIndexer(memorySQLitePath: await storage.path)
    }
}
