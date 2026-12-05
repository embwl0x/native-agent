import Foundation
// Blueprint: | `ContextFlowStoreError.swift` | Context store pruning receipt and checked storage failures |

public struct ContextStorePruneResult: Codable, Equatable, Sendable {
    public let deletedGenerations: Int
    public let deletedAtomVersions: Int
    public let deletedSourceVersions: Int

    public init(
        deletedGenerations: Int,
        deletedAtomVersions: Int,
        deletedSourceVersions: Int
    ) {
        self.deletedGenerations = deletedGenerations
        self.deletedAtomVersions = deletedAtomVersions
        self.deletedSourceVersions = deletedSourceVersions
    }

    /// An all-zero prune frees no pages, so VACUUM would only rewrite the database.
    public var totalDeleted: Int {
        deletedGenerations + deletedAtomVersions + deletedSourceVersions
    }
}

public enum ContextFlowStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case emptyGeneration
    case duplicateSource(String)
    case sourceRemovedAndChanged(String)
    case duplicateAtom(String)
    case atomSourceMismatch(atomID: String, expectedSourceID: String)
    case generationNotFound(Int64)
    case malformedStoredValue(String)

    public var description: String {
        switch self {
        case .emptyGeneration:
            "a noninitial generation has no source changes or removals"
        case .duplicateSource(let id):
            "duplicate source in generation: \(id)"
        case .sourceRemovedAndChanged(let id):
            "source cannot be changed and removed in one generation: \(id)"
        case .duplicateAtom(let id):
            "duplicate active atom id: \(id)"
        case .atomSourceMismatch(let atomID, let expectedSourceID):
            "atom \(atomID) does not belong to source \(expectedSourceID)"
        case .generationNotFound(let id):
            "context generation not found: \(id)"
        case .malformedStoredValue(let field):
            "malformed stored context value: \(field)"
        }
    }
}
