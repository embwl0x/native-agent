import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
// Blueprint: | `MacSyncEngine+Snapshots.swift` | Revision-fenced phone snapshot pass orchestration and shared pass accounting. |

public typealias DeviceSyncSnapshotRows = any Encodable & Sendable

extension MacSyncEngine {
    nonisolated static let turnSummariesSnapshotFilename = "turn_summaries.json"
    nonisolated static let organismLivingStatusSnapshotFilename = "organism_living_status.json"

    public enum SnapshotWriteScope: Sendable {
        case standard
        case chatSessions
        case workActivity

        func including(_ other: Self?) -> Self {
            if self == .standard || other == .standard { return .standard }
            return self == .chatSessions || other == .chatSessions ? .chatSessions : .workActivity
        }
    }

    public func writeSnapshots(
        forceHeavy: Bool = false,
        republish: Bool = false,
        includeChatTranscripts: Bool = false,
        scope: SnapshotWriteScope = .standard,
        repairFiles: Set<String> = []
    ) async {
        guard isActive, let snapshotDir else { return }
        if snapshotWriteInFlight {
            snapshotWriteQueuedScope = scope.including(snapshotWriteQueuedScope)
            snapshotWriteQueuedNeedsHeavy = snapshotWriteQueuedNeedsHeavy || forceHeavy
            snapshotWriteQueuedNeedsRepublish = snapshotWriteQueuedNeedsRepublish || republish
            snapshotWriteQueuedRepairs.formUnion(repairFiles)
            snapshotWriteQueuedNeedsChatTranscripts =
                snapshotWriteQueuedNeedsChatTranscripts || includeChatTranscripts
            return
        }
        let lifecycleGeneration = snapshotLifecycleGeneration
        snapshotWriteInFlight = true
        defer {
            snapshotWriteInFlight = false
            if snapshotFacesDirty {
                snapshotFacesDirty = false
                snapshotWriteQueuedScope = SnapshotWriteScope.workActivity.including(snapshotWriteQueuedScope)
            }
            if snapshotIntegrityReconcileQueued, isActive { requestSnapshotIntegrityPass() }
            if isActive, let queuedScope = snapshotWriteQueuedScope {
                snapshotWriteQueuedScope = nil
                let queuedForceHeavy = snapshotWriteQueuedNeedsHeavy
                let queuedRepublish = snapshotWriteQueuedNeedsRepublish
                let queuedRepairs = snapshotWriteQueuedRepairs
                let queuedIncludeChatTranscripts = snapshotWriteQueuedNeedsChatTranscripts
                snapshotWriteQueuedNeedsHeavy = false
                snapshotWriteQueuedNeedsRepublish = false
                snapshotWriteQueuedRepairs = []
                snapshotWriteQueuedNeedsChatTranscripts = false
                Task { @MainActor in
                    await self.writeSnapshots(
                        forceHeavy: queuedForceHeavy,
                        republish: queuedRepublish,
                        includeChatTranscripts: queuedIncludeChatTranscripts,
                        scope: queuedScope, repairFiles: queuedRepairs
                    )
                }
            }
        }

        await Task.yield()
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let heavy = forceHeavy || snapshotWriteQueuedNeedsHeavy
        let repairs = repairFiles.union(snapshotWriteQueuedRepairs)
        let republish = republish || snapshotWriteQueuedNeedsRepublish
        if republish {
            snapshotFileDigests.removeAll()
            sync.bridge.invalidateMobileSnapshotPublication()
        }
        let transcripts = includeChatTranscripts || snapshotWriteQueuedNeedsChatTranscripts
        let mergedScope = scope.including(snapshotWriteQueuedScope)
        snapshotWriteQueuedScope = nil
        snapshotWriteQueuedNeedsHeavy = false
        snapshotWriteQueuedNeedsRepublish = false
        snapshotWriteQueuedRepairs = []
        snapshotWriteQueuedNeedsChatTranscripts = false
        await buildAndWriteSnapshots(
            forceHeavy: heavy, includeChatTranscripts: transcripts, scope: mergedScope,
            snapshotDir: snapshotDir, lifecycleGeneration: lifecycleGeneration, repairFiles: repairs, republish: republish
        )
    }

    func encodeSnapshot<Value: Encodable & Sendable>(_ value: Value) async throws -> Data {
        try await MobileSnapshotBuilder.shared.encode(value)
    }

    private func buildAndWriteSnapshots(
        forceHeavy: Bool, includeChatTranscripts: Bool, scope: SnapshotWriteScope,
        snapshotDir: URL, lifecycleGeneration: UInt64, repairFiles: Set<String>, republish: Bool
    ) async {
        if scope == .workActivity {
            await writeWorkActivitySnapshots(in: snapshotDir, lifecycleGeneration: lifecycleGeneration)
            return
        }
        requestWorkActivityPublication()
        let includeHeavySnapshots = forceHeavy
        let includeTranscriptSnapshots = forceHeavy || includeChatTranscripts
        if scope == .chatSessions, !forceHeavy {
            await writeChatSessionSnapshots(
                includeTranscripts: includeChatTranscripts,
                snapshotDir: snapshotDir,
                lifecycleGeneration: lifecycleGeneration
            )
            return
        }

        let readRevision = Date().timeIntervalSince1970

        do {
            let api = try sync.owner
            let pass = MacSyncSnapshotPass(snapshotDir: snapshotDir, lifecycleGeneration: lifecycleGeneration,
                readRevision: readRevision)
            pass.repairFiles = repairFiles
            let reads = try await readSnapshotSources(pass, api: api, includeHeavySnapshots: includeHeavySnapshots,
                includeTranscriptSnapshots: includeTranscriptSnapshots)
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            try await writeWorkSnapshots(reads, pass, api: api, repairFiles: repairFiles)
            try await writeRuntimeSnapshots(reads, pass, api: api, includeHeavySnapshots: includeHeavySnapshots,
                includeTranscriptSnapshots: includeTranscriptSnapshots, repairFiles: repairFiles)

            await commitSnapshots(pass.committedSnapshots, skipped: pass.skippedSnapshotGroups,
                attempted: pass.attemptedSnapshotGroups, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision, republish: republish)

        } catch {
            syncError = "Snapshot error: \(error.localizedDescription)"
        }
        await sync.retryRequestedResults()
    }

    final class MacSyncSnapshotPass {
        let snapshotDir: URL
        let lifecycleGeneration: UInt64
        let readRevision: Double
        var repairFiles: Set<String> = []
        var attemptedSnapshotGroups = Set<String>()
        var skippedSnapshotGroups: [String: String] = [:]
        var committedSnapshots: [String: SnapshotCommit] = [:]

        init(snapshotDir: URL, lifecycleGeneration: UInt64, readRevision: Double) {
            self.snapshotDir = snapshotDir
            self.lifecycleGeneration = lifecycleGeneration
            self.readRevision = readRevision
        }

        func recordFetchFailure(_ label: String, _ error: Error) {
            let reason = error.localizedDescription
            attemptedSnapshotGroups.insert(label)
            skippedSnapshotGroups[label] = reason
            nativeLog("[MacSyncEngine] snapshot fetch failed for %@ — keeping last good file: %@", label, "\(error)")
        }
        func recordGroupSkip(_ label: String, _ reason: String) {
            attemptedSnapshotGroups.insert(label)
            skippedSnapshotGroups[label] = reason
            nativeLog("[MacSyncEngine] snapshot group %@ SKIPPED — keeping last good file: %@", label, reason)
        }
    }
}
