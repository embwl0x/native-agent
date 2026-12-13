import Foundation
import PersistenceCore
// Blueprint: | `REMGrowthEvictionHistory.swift` | Retain and reconcile exact displaced Growth passages |


public enum REMGrowthEvictionState: String, Sendable, Codable, Equatable {
    case pending
    case committed
}

public struct REMGrowthEvictionRecord: Sendable, Codable, Equatable {
    public var id: String
    public var evictedAt: String
    public var summary: String
    public var passage: String
    public var sourceLines: Int
    public var proposalRefs: [REMGrowthEvictionProposalRef]
    public var state: REMGrowthEvictionState
    public var reconciled: Bool?

    public init(
        id: String,
        evictedAt: String,
        summary: String,
        passage: String,
        sourceLines: Int,
        proposalRefs: [REMGrowthEvictionProposalRef] = [],
        state: REMGrowthEvictionState,
        reconciled: Bool? = nil
    ) {
        self.id = id
        self.evictedAt = evictedAt
        self.summary = summary
        self.passage = passage
        self.sourceLines = sourceLines
        self.proposalRefs = proposalRefs
        self.state = state
        self.reconciled = reconciled
    }

    public var isCommitted: Bool { state == .committed }
}

public struct REMGrowthEvictionProposalRef: Sendable, Codable, Equatable {
    public var proposalId: String
    public var targetDoc: String
    public var createdAt: String
    public var approvalId: String?
    public var evidenceDates: [String]

    public init(
        proposalId: String,
        targetDoc: String,
        createdAt: String,
        approvalId: String? = nil,
        evidenceDates: [String] = []
    ) {
        self.proposalId = proposalId
        self.targetDoc = targetDoc
        self.createdAt = createdAt
        self.approvalId = approvalId
        self.evidenceDates = evidenceDates
    }
}

public enum REMGrowthEvictionHistory {
    public static func fileURL(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("growth_history", isDirectory: true)
            .appendingPathComponent("evictions.jsonl")
    }

    public static func pointer(id: String) -> String {
        "(full passage retained: growth_history/evictions.jsonl#\(id))"
    }

    public static func append(
        _ record: REMGrowthEvictionRecord,
        dataRoot: URL
    ) async throws {
        let url = fileURL(dataRoot: dataRoot)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await DurableFiles.withFileLock(url) {
            if try existingKeys(url: url).contains(dedupeKey(record)) { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try await DurableFiles.appendJSONL(JSONValue.parse(encoder.encode(record)), to: url)
        }
    }

    public static func loadAll(dataRoot: URL) throws -> [REMGrowthEvictionRecord] {
        try read(fileURL(dataRoot: dataRoot))
    }

    @discardableResult
    public static func reconcilePending(
        growthBody: String,
        dataRoot: URL,
        kgNodeExists: @Sendable (String) async throws -> Bool
    ) async throws -> Int {
        let rows = try loadAll(dataRoot: dataRoot)
        guard !rows.isEmpty else { return 0 }
        let committed = Set(rows.filter(\.isCommitted).map(\.id))
        var repaired = 0
        var handled = Set<String>()
        for row in rows where row.state == .pending
            && !committed.contains(row.id)
            && !handled.contains(row.id)
            && !row.passage.isEmpty
            && !growthBody.contains(row.passage)
        {
            handled.insert(row.id)
            guard try await kgNodeExists(row.id) else { continue }
            var fixed = row
            fixed.state = .committed
            fixed.reconciled = true
            try await append(fixed, dataRoot: dataRoot)
            repaired += 1
        }
        return repaired
    }

    private static func dedupeKey(_ record: REMGrowthEvictionRecord) -> String {
        "\(record.id)|\(record.state.rawValue)"
    }

    private static func existingKeys(url: URL) throws -> Set<String> {
        Set(try read(url).map(dedupeKey))
    }

    private static func read(_ url: URL) throws -> [REMGrowthEvictionRecord] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        guard data.isEmpty || data.last == 0x0A else {
            throw PersistenceCoreError.ioFailure("GROWTH eviction history has an unfinished row at \(url.path); preserve and repair the ledger before retrying")
        }
        let decoder = JSONDecoder()
        return try data.split(separator: 0x0A).enumerated().map { index, line in
            do { return try decoder.decode(REMGrowthEvictionRecord.self, from: Data(line)) }
            catch {
                throw PersistenceCoreError.ioFailure(
                    """
                        GROWTH eviction history row \(index + 1) at \(url.path) is unreadable: \(error.localizedDescription). Preserve and repair the ledger \
                        before retrying
                        """)
            }
        }
    }
}
