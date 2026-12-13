import Darwin
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskJournal+Compaction.swift` | Publish and replay one checked previous Desk compaction generation |

extension DeskStore {
    struct RetainedCompaction {
        let seed: DeskCompactionBase?
        let base: DeskCompactionBase
        let journal: [DeskOp]
    }

    private static let pendingCompactionRelativePath = "desk/desk_compaction_pending"
    private static let stagedPreviousOpsRelativePath = "desk/desk_ops.prev.pending.jsonl"
    var pendingCompactionPath: URL { dataRoot.appendingPathComponent(Self.pendingCompactionRelativePath) }
    private static let previousBaseRelativePath = "desk/desk_ops_base.prev.json"
    private static let previousOpsRelativePath = "desk/desk_ops.prev.jsonl"
    private var previousBasePath: URL { dataRoot.appendingPathComponent(Self.previousBaseRelativePath) }
    private var previousOpsPath: URL { dataRoot.appendingPathComponent(Self.previousOpsRelativePath) }
    private var stagedPreviousOpsPath: URL { dataRoot.appendingPathComponent(Self.stagedPreviousOpsRelativePath) }

    package static let journalBackupRelativePaths = [baseRelativePath, opsRelativePath, previousBaseRelativePath, previousOpsRelativePath,
                                                     stagedPreviousOpsRelativePath, pendingCompactionRelativePath]

    package func withJournalLock<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await DurableFiles.withFileLock(opsPath, operation)
    }

    func compactIfNeededUnlocked(state: DeskState, retentionDay: String?, feed: DeskFeed) async throws {
        guard let pending = SnapshotTailOpLog.fileStamp(pendingCompactionPath) else {
            throw DeskError.journalUnavailable(path: pendingCompactionPath.path, reason: "Cannot check pending compaction.")
        }
        guard pending != .absent || feed.compactionRowCount >= opsCompactionThreshold else { return }
        guard let base = Self.compactionBase(state: state, feed: feed, at: DeskClock.nowISO()) else { return }
        let journal = try Data(contentsOf: opsPath)
        let previous: JSONValue = .object([
            "base": feed.base?.toJSON() ?? .null,
            "journalSHA256": .string(SHA256Hex.of(journal)),
            "compactedAt": .string(base.compactedAt),
            "retentionDay": retentionDay.map(JSONValue.string) ?? .null,
        ])
        if pending == .absent {
            try await DurableFiles.writeDataAtomicDurableAsync(Data(), to: pendingCompactionPath)
        }
        try finishRetainedPublicationUnlocked()
        try await DurableFiles.writeDataAtomicDurableAsync(journal, to: stagedPreviousOpsPath)
        try await DurableFiles.writeDataAtomicDurableAsync(try previous.serializedData(pretty: true), to: previousBasePath)
        try publishRetainedJournalUnlocked()
        try await SnapshotTailOpLog.commitCompaction(
            baseJSON: base.toJSON(), tailRows: [], basePath: basePath, opsPath: opsPath
        )
        try clearPendingCompactionUnlocked()
    }

    func finishPendingCompactionUnlocked() async throws -> Bool {
        guard let pending = SnapshotTailOpLog.fileStamp(pendingCompactionPath) else {
            throw DeskError.journalUnavailable(path: pendingCompactionPath.path, reason: "Cannot check pending compaction.")
        }
        guard pending != .absent else { return false }
        let feed = try await readFeedUnlocked()
        if feed.ops.isEmpty {
            guard let base = feed.base, let retained = try? retainedCompactionUnlocked(), base.toJSON() == retained.base.toJSON() else {
                throw DeskError.compactionBoundaryUnavailable
            }
            try finishRetainedPublicationUnlocked()
            try clearPendingCompactionUnlocked()
        } else {
            let reduction = Reduction(base: feed.base, feed.ops)
            try await compactIfNeededUnlocked(state: reduction.state, retentionDay: reduction.retentionDay, feed: feed)
        }
        return true
    }

    private func clearPendingCompactionUnlocked() throws {
        guard unlink(pendingCompactionPath.path) == 0 else {
            throw DeskError.journalUnavailable(path: pendingCompactionPath.path, reason: "Cannot clear pending compaction.")
        }
        try DurableFiles.syncDirectory(deskDir)
    }

    private func finishRetainedPublicationUnlocked() throws {
        let staged: Data
        let metadata: Data
        do {
            staged = try Data(contentsOf: stagedPreviousOpsPath)
            metadata = try Data(contentsOf: previousBasePath)
        } catch CocoaError.fileReadNoSuchFile { return }
        if (try? JSONValue.parse(metadata))?.objectValue?["journalSHA256"]?.stringValue == SHA256Hex.of(staged) {
            try publishRetainedJournalUnlocked()
        }
    }

    private func publishRetainedJournalUnlocked() throws {
        guard rename(stagedPreviousOpsPath.path, previousOpsPath.path) == 0 else {
            throw DeskError.journalUnavailable(path: stagedPreviousOpsPath.path, reason: "Cannot publish the retained Desk journal.")
        }
        try DurableFiles.syncDirectory(deskDir)
    }

    func retainedCompactionUnlocked() throws -> RetainedCompaction {
        let previous = try JSONValue.parse(Data(contentsOf: previousBasePath)).objectValue
        guard let seedJSON = previous?["base"], let compactedAt = previous?["compactedAt"]?.stringValue,
              let digest = previous?["journalSHA256"]?.stringValue else {
            throw DeskError.compactionRebuildUnavailable
        }
        let retentionDay: String?
        switch previous?["retentionDay"] {
        case .string(let day)?: retentionDay = day
        case .null?: retentionDay = nil
        default: throw DeskError.compactionRebuildUnavailable
        }
        guard let data = [previousOpsPath, stagedPreviousOpsPath].lazy.compactMap({ try? Data(contentsOf: $0) })
            .first(where: { SHA256Hex.of($0) == digest }) else {
            throw DeskError.compactionRebuildUnavailable
        }
        let seed = DeskCompactionBase.fromJSON(seedJSON)
        guard seed != nil || seedJSON == .null else { throw DeskError.compactionRebuildUnavailable }
        let (journal, report) = DurableFiles.decodeJSONL(data) { row, _ in DeskOp.fromJSON(row) }
        guard report.malformedLineCount == 0, !report.trailingPartialLine else {
            throw DeskError.compactionRebuildUnavailable
        }
        try Self.validateAliasDomain(base: seed, ops: journal)
        let feed = Self.feed(base: seed, ops: journal)
        let state = Reduction(base: seed, feed.ops).state(retainingWorkOn: retentionDay)
        guard let base = Self.compactionBase(state: state, feed: feed, at: compactedAt) else {
            throw DeskError.compactionRebuildUnavailable
        }
        return RetainedCompaction(seed: seed, base: base, journal: journal)
    }

    private static func compactionBase(state: DeskState, feed: DeskFeed, at compactedAt: String) -> DeskCompactionBase? {
        guard let lastOpId = feed.ops.last?.opId, !lastOpId.isEmpty else { return nil }
        let liveHandles = Set(state.items.map(\.handle))
        let aliasHighWater = Self.foldAliasHighWater(seed: feed.base?.aliasHighWater ?? [:], ops: feed.ops)
            .filter { $0.key.isEmpty || liveHandles.contains($0.key) }
        let lastNonTerminal = Self.foldLastNonTerminal(seed: feed.base?.lastNonTerminal ?? [:], ops: feed.ops)
            .filter { liveHandles.contains($0.key) }
        return DeskCompactionBase(
            state: state, aliasHighWater: aliasHighWater, lastNonTerminal: lastNonTerminal,
            lastCompactedOpId: lastOpId, compactedAt: compactedAt, compactedOpCount: feed.fileOpCount
        )
    }
}
