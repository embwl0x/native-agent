import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
// Blueprint: | `MacSyncEngine+Snapshots.swift` | What the phone shows beside the agent's pages, built and sent while a phone looks, when a phone asks for them once, or for the Doctor's repair; with nobody looking what changed is owed to the next look. Revision-fenced passes and their shared accounting. |

public typealias DeviceSyncSnapshotRows = any Encodable & Sendable

extension MacSyncEngine {
    nonisolated static let turnSummariesSnapshotFilename = "turn_summaries.json"
    nonisolated static let organismLivingStatusSnapshotFilename = "organism_living_status.json"

    public enum SnapshotWriteScope: Sendable {
        case standard
        case workActivity

        func including(_ other: Self?) -> Self {
            self == .standard || other == .standard ? .standard : .workActivity
        }
    }

    struct SnapshotRequest: Sendable {
        var scope: SnapshotWriteScope
        var isHeavy = false
        var republishes = false
        var repairs: Set<String> = []
        var asked: [String: Date] = [:]

        func including(_ other: Self?) -> Self {
            guard let other else { return self }
            return Self(scope: scope.including(other.scope), isHeavy: isHeavy || other.isHeavy,
                        republishes: republishes || other.republishes, repairs: repairs.union(other.repairs),
                        asked: asked.merging(other.asked) { max($0, $1) })
        }
    }

    public func writeSnapshots(
        forceHeavy: Bool = false,
        republish: Bool = false,
        scope: SnapshotWriteScope = .standard,
        repairFiles: Set<String> = []
    ) async {
        guard isActive, snapshotDir != nil else { return }
        let request = SnapshotRequest(scope: scope, isHeavy: forceHeavy, republishes: republish, repairs: repairFiles)
        if sync.phonesLooking.isAny { await write(request) }
        else { snapshotsOwed = request.including(snapshotsOwed) }
    }

    func answer(_ device: String, asked: Date) async {
        await write(SnapshotRequest(scope: .standard, asked: [device: asked]))
    }

    func write(_ asked: SnapshotRequest) async {
        guard isActive, let snapshotDir else { return }
        guard !snapshotWriteInFlight else {
            snapshotsNext = asked.including(snapshotsNext)
            return
        }
        let lifecycleGeneration = snapshotLifecycleGeneration
        snapshotWriteInFlight = true
        defer {
            snapshotWriteInFlight = false
            resumeSnapshotIntegrityPass()
            if isActive, let next = takeNextSnapshots() { Task { await write(next) } }
        }

        await Task.yield()
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let request = asked.including(takeNextSnapshots())
        if request.republishes {
            snapshotFileDigests.removeAll()
            sync.bridge.invalidateMobileSnapshotPublication()
        }
        if request.scope != .workActivity {
            await buildAndWriteSnapshots(
                forceHeavy: request.isHeavy,
                snapshotDir: snapshotDir, lifecycleGeneration: lifecycleGeneration, repairFiles: request.repairs, republish: request.republishes
            )
        }
        await writeWorkActivitySnapshots(in: snapshotDir, lifecycleGeneration: lifecycleGeneration)
        guard lifecycleGeneration == snapshotLifecycleGeneration, request.republishes || !request.asked.isEmpty else { return }
        await sync.zone.owePages(.init(asked: request.asked, isRepair: request.republishes))
    }

    private func takeNextSnapshots() -> SnapshotRequest? {
        var next = snapshotsNext
        snapshotsNext = nil
        if sync.phonesLooking.isAny {
            next = next?.including(snapshotsOwed) ?? snapshotsOwed
            snapshotsOwed = nil
        }
        return next
    }

    private func buildAndWriteSnapshots(
        forceHeavy: Bool,
        snapshotDir: URL, lifecycleGeneration: UInt64, repairFiles: Set<String>, republish: Bool
    ) async {
        let readRevision = Date().timeIntervalSince1970

        do {
            let api = try sync.owner
            let pass = MacSyncSnapshotPass(snapshotDir: snapshotDir, lifecycleGeneration: lifecycleGeneration,
                readRevision: readRevision, repairFiles: repairFiles)
            let reads = await readSnapshotSources(pass, api: api, includeHeavySnapshots: forceHeavy)
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            await writeWorkSnapshots(reads, pass, api: api)
            await writeRuntimeSnapshots(reads, pass, api: api, includeHeavySnapshots: forceHeavy)

            await commitSnapshots(pass.committedSnapshots, skipped: pass.skippedSnapshotGroups,
                attempted: pass.attemptedSnapshotGroups, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision, republish: republish)

        } catch {
            syncError = "Snapshot error: \(error.localizedDescription)"
        }
    }

    final class MacSyncSnapshotPass {
        let snapshotDir: URL
        let lifecycleGeneration: UInt64
        let readRevision: Double
        let repairFiles: Set<String>
        var attemptedSnapshotGroups = Set<String>()
        var skippedSnapshotGroups: [String: String] = [:]
        var committedSnapshots: [String: SnapshotCommit] = [:]

        init(snapshotDir: URL, lifecycleGeneration: UInt64, readRevision: Double, repairFiles: Set<String>) {
            self.repairFiles = repairFiles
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
