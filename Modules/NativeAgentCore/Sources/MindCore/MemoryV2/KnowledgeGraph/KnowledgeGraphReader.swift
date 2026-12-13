import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `KnowledgeGraphReader.swift` | `KnowledgeGraphReader`: bounded checked canonical reads |


public enum KnowledgeGraphReadError: Error, LocalizedError, Sendable {
    case malformedEnvelope(String)
    case paginationLimitExceeded(Int)
    case queryLimitExceeded(maximumBytes: Int, maximumTokens: Int)
    case relationshipLimitExceeded(Int)

    public var errorDescription: String? {
        switch self {
        case .malformedEnvelope(let detail):
            return "Knowledge graph projection was malformed: \(detail)"
        case .paginationLimitExceeded(let limit):
            return "Knowledge graph projection exceeded its \(limit)-page safety bound"
        case .queryLimitExceeded(let bytes, let tokens):
            return "Knowledge graph query exceeded its safety bound (\(bytes) bytes / \(tokens) tokens)"
        case .relationshipLimitExceeded(let limit):
            return "Knowledge graph projection exceeded its \(limit)-relationship safety bound"
        }
    }
}

public enum KnowledgeGraphEntityResult: Sendable {
    case found(JSONValue)
    case notFound
}


public struct KnowledgeGraphReader: Sendable {
    public let graphPath: URL

    public init(graphPath: URL) {
        self.graphPath = graphPath
    }

    public static func defaultPath() -> URL {
        DataRootPaths.memoryDatabase(in: PersistenceCore.defaultDataRoot())
    }

    public func allEntitiesChecked(page: Int) async throws -> JSONValue {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.pageFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), page: page)
    }

    package func overviewChecked(limit: Int, surface: String) async throws -> JSONValue {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.overviewFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), limit: limit, surface: surface)
    }

    package func filteredEntitiesChecked(limit: Int, surface: String, matching: @escaping @Sendable (JSONValue) -> Bool) async throws -> JSONValue {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.filteredEntitiesFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), surface: surface, limit: limit, matching: matching)
    }

    public func searchChecked(q: String, surface: String, now: Date = Date()) async throws -> JSONValue {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.searchFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), query: q, surface: surface, now: now)
    }

    public func entityChecked(id: String, surface: String) async throws -> KnowledgeGraphEntityResult {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.entityFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), id: id, surface: surface)
    }

    public func entitiesChecked(ids: [String], surface: String) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        guard !ids.isEmpty else { return [:] }
        return try await KnowledgeGraphStore.entitiesFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), ids: ids, surface: surface)
    }

    public func completeSnapshotChecked(maxPages: Int = 500, surface: String? = nil, personaID: String? = nil) async throws -> JSONValue {
        try Task.checkCancellation()
        return try await KnowledgeGraphStore.completeSnapshotFromMemoryV2(
            memoryDir: graphPath.deletingLastPathComponent(), maxPages: maxPages,
            surface: surface, personaID: personaID)
    }
}


public func makeKnowledgeGraphReader(
    graphPath: URL? = nil
) -> KnowledgeGraphReader {
    return KnowledgeGraphReader(
        graphPath: graphPath ?? KnowledgeGraphReader.defaultPath()
    )
}
