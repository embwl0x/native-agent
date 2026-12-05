import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import SenseCore
// Blueprint: | `MacSyncEngine+SnapshotFiles.swift` | Revisioned wire bytes, checked file commits, publication and staleness accounting. |

extension MacSyncEngine {
    func writeSnapshot<T: Encodable & Sendable>(
        _ value: T, to filename: String, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double,
        changed: inout [String: Data], skipped: inout [String: String], attempted: inout Set<String>
    ) async {
        let build: SnapshotGroupBuild
        do { build = .built(try await encodeSnapshot(value)) }
        catch { build = .skipped("encoding failed: \(error.localizedDescription)") }
        await writeSnapshot(build, to: filename, in: snapshotDir,
            lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
            changed: &changed, skipped: &skipped, attempted: &attempted)
    }

    func writeSnapshot(
        _ build: SnapshotGroupBuild, to filename: String, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double,
        changed: inout [String: Data], skipped: inout [String: String], attempted: inout Set<String>,
        alreadyWireBytes: Bool = false
    ) async {
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let group = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        attempted.insert(group)
        switch build {
        case .skipped(let reason): skipped[group] = reason
        case .built(let data):
            switch await writeSnapshotData(data, to: filename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                alreadyWireBytes: alreadyWireBytes) {
            case .changed(let bytes): changed[filename] = bytes
            case .failed(let reason): skipped[group] = "write failed: \(reason)"
            case .unchanged: break
            }
        }
    }

    func commitSnapshots(
        _ changed: [String: Data], skipped: [String: String], attempted: Set<String>, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double
    ) async {
        var committedSnapshots = changed
        var skippedSnapshotGroups = skipped
        var attemptedSnapshotGroups = attempted
        let faceInputs = await writeFaceSnapshots(in: snapshotDir, lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
            changed: &committedSnapshots, skipped: &skippedSnapshotGroups, attempted: &attemptedSnapshotGroups)
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let digests = snapshotFileDigests
        let prunedDigests = await MobileSnapshotBuilder.shared.build { Self.digestsPrunedToExistingFiles(digests, in: snapshotDir) }
        if prunedDigests.count != snapshotFileDigests.count {
            snapshotFileDigests = prunedDigests
            await saveSnapshotDigests()
        }
        if !committedSnapshots.isEmpty {
            let failed = await publishChangedSnapshots(
                committedSnapshots,
                in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration
            )
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            var publicationSkips = Self.publishFailureSkips(failed, changed: Set(committedSnapshots.keys))
            if let omissions = skippedSnapshotGroups["faces"], let failure = publicationSkips["faces"] {
                publicationSkips["faces"] = omissions + "; " + failure
            }
            skippedSnapshotGroups.merge(publicationSkips) { _, publish in publish }
        }
        if let faceInputs, skippedSnapshotGroups["faces"] == nil, !Task.isCancelled,
           lifecycleGeneration == snapshotLifecycleGeneration, isActive, let digest = snapshotFileDigests[Self.facesSnapshotFilename] {
            Self.lastFaceBuild = (snapshotDir, lifecycleGeneration, faceInputs, digest)
        }
        let currentSkips = skippedSnapshotGroups
        let currentAttempts = attemptedSnapshotGroups
        let unresolvedSnapshotGroups = await MobileSnapshotBuilder.shared.build {
            Self.updateSnapshotSkipState(
                currentSkips: currentSkips, attemptedGroups: currentAttempts,
                dataRoot: PersistenceCore.defaultDataRoot()
            )
        }
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        if unresolvedSnapshotGroups.isEmpty {
            let questionsFailure = await sync.needsUser.failure
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            syncError = questionsFailure.map { "Desk questions remain owed: " + $0 }
        } else {
            let messages = NAMobileSnapshotGroup.stalenessMessages(unresolvedSnapshotGroups)
            syncError = messages.keys.sorted().first.flatMap { messages[$0] }
                ?? "iPhone updates could not be prepared. The last received data is still available. Open Connection in Settings to check the Mac link."
        }
        committedSnapshots = [:]
        if let stalenessMarker = await MobileSnapshotBuilder.shared.build({
            Self.snapshotStalenessMarkerData(unresolvedGroups: unresolvedSnapshotGroups)
        }) {
            var markerAttempts = Set<String>()
            await writeSnapshot(.built(stalenessMarker), to: Self.snapshotStalenessFilename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &committedSnapshots, skipped: &skippedSnapshotGroups, attempted: &markerAttempts)
        }
        if !committedSnapshots.isEmpty {
            await publishChangedSnapshots(
                committedSnapshots,
                in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration
            )
        }
    }

    /// Publish before checkpointing; failed groups must invalidate their digests for retry.
    @discardableResult
    func publishChangedSnapshots(
        _ committed: [String: Data],
        in snapshotDir: URL,
        lifecycleGeneration: UInt64
    ) async -> [NAMobileSnapshotGroup: DeviceSyncError] {
        let changedFilenames = Set(committed.keys)
        let groups = NAMobileSnapshotGroup.groups(containingAny: changedFilenames)
        let failures = await sync.bridge.publishMobileSnapshotStatus(
            groups: groups,
            snapshotDirectory: snapshotDir,
            committed: committed,
            shouldPublish: { self.snapshotLifecycleGeneration == lifecycleGeneration && self.isActive }
        ) ?? [:]
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return [:] }
        if !failures.isEmpty {
            let messages = NAMobileSnapshotGroup.stalenessMessages(Self.publishFailureSkips(failures, changed: changedFilenames))
            syncError = messages.keys.sorted().first.flatMap { messages[$0] }
            forgetSnapshotDigests(for: changedFilenames)
        }
        await saveSnapshotDigests()
        return failures
    }

    /// Mark only files this pass changed; unchanged phone copies must not acquire badges that cannot clear until a rewrite.
    nonisolated static func publishFailureSkips(_ failures: [NAMobileSnapshotGroup: DeviceSyncError],
                                                changed: Set<String>) -> [String: String] {
        var skips: [String: String] = [:]
        for (group, reason) in failures {
            for filename in group.filenames where changed.contains(filename) {
                let page = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
                skips[page] = "publish failed (\(group.rawValue)): \(reason.localizedDescription)"
                skips["_message.\(page)"] = NAMobileSnapshotGroup.stalePageMessage(page, recovery: reason.snapshotRecoveryMessage)
            }
        }
        return skips
    }

    private func forgetSnapshotDigests(for filenames: Set<String>) {
        guard !filenames.isEmpty else { return }
        for filename in filenames {
            snapshotFileDigests.removeValue(forKey: filename)
        }
    }

    private nonisolated static let revisionedSnapshotFiles: Set<String> = [
        "approvals.json", "inbox.json", "memories.json", "memory_proposals.json"
    ]

    nonisolated static func revisionedSnapshotData(_ data: Data, revision: Double) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["revision": revision,
            "value": JSONSerialization.jsonObject(with: data)], options: [.sortedKeys])
    }

    func writeSnapshotData(
        _ data: Data,
        to filename: String,
        in snapshotDir: URL,
        lifecycleGeneration expectedLifecycleGeneration: UInt64,
        readRevision: Double,
        alreadyWireBytes: Bool = false
    ) async -> SnapshotFileWriteResult {
        var data = data
        if let cap = Self.rowFileByteCaps[filename] {
            let bounded = await MobileSnapshotBuilder.shared.build { [data] in Self.newestRows(data, maxBytes: cap) }
            if bounded.dropped > 0 {
                nativeLog("[MacSyncEngine] %@ over %d bytes — kept the newest rows, dropped %d", filename, cap, bounded.dropped)
            }
            data = bounded.data
        }
        if !alreadyWireBytes || Self.rowFileByteCaps[filename] != nil {
            do {
                data = try await MobileSnapshotBuilder.shared.build { [data] in
                    try MobileSnapshotBuilder.wireBytes(data)
                }
            } catch { return .failed("Snapshot state could not be compared: \(error.localizedDescription)") }
        }
        let digest = await MobileSnapshotBuilder.shared.build { [data] in MacSyncSnapshotIntegrity.digest(data) }
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive else { return .unchanged }
        let url = snapshotDir.appendingPathComponent(filename)
        if snapshotFileDigests[filename]?.payload == digest { return .unchanged }
        if Self.revisionedSnapshotFiles.contains(filename) {
            do { data = try await MobileSnapshotBuilder.shared.build { [data] in try Self.revisionedSnapshotData(data, revision: readRevision) } }
            catch { return .failed(error.localizedDescription) }
        }
        let wireDigest = await MobileSnapshotBuilder.shared.build { [data] in MacSyncSnapshotIntegrity.digest(data) }
        do {
            let equal = try await VolumeIO.run { [data] in
                do { return try VolumeIO.contents(of: url) == data }
                catch { if Self.isNoSuchFileError(error) { return false }; throw error }
            }
            guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive else { return .unchanged }
            if equal {
                // A lost digest can owe publication of these bytes without replacing the file.
                snapshotFileDigests[filename] = SnapshotFileDigest(payload: digest, wire: wireDigest)
                return .changed(data)
            }
        } catch {
            // These bytes are a derived copy; an unreadable comparison cannot block its canonical producer's replacement.
            nativeLog("[MacSyncEngine] Rebuilding unreadable snapshot %@: %@", filename, error.localizedDescription)
        }
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive, !Task.isCancelled else { return .unchanged }
        // Await the coordinated write before recording its digest or admitting another snapshot pass.
        let writeResult = await VolumeIO.result { [data, url] in
            Self.coordinatedWriteReturningError(data: data, to: url)
        }
        let writeError: String?
        switch writeResult {
        case .success(let error): writeError = error
        case .failure(let error): writeError = "Snapshot commit is unverified: \(error.localizedDescription). Reconcile this file before publishing."
        }
        // Foundation writes cannot cancel after entry; invalidate captured-cache digests before admitting a restarted pass.
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration,
              isActive else {
            snapshotFileDigests.removeValue(forKey: filename)
            await saveSnapshotDigests()
            return .unchanged
        }
        if let writeError {
            snapshotFileDigests.removeValue(forKey: filename)
            await saveSnapshotDigests()
            syncError = "Snapshot write failed for \(filename): \(writeError)"
            return .failed(writeError)
        }
        snapshotFileDigests[filename] = SnapshotFileDigest(payload: digest, wire: wireDigest)
        return .changed(data)
    }

    /// Bound each row file below the shared 800 KiB published/8 MiB raw envelope so one store cannot fail its siblings.
    nonisolated static let rowFileByteCaps: [String: Int] = [
        "sessions.json": 1_048_576,
        "memories.json": 1_048_576,
    ]

    nonisolated static func newestRows(_ data: Data, maxBytes: Int) -> (data: Data, dropped: Int) {
        guard data.count > maxBytes,
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return (data, 0) }
        func stamp(_ row: Any) -> String {
            let object = row as? [String: Any]
            return object?["updatedAt"] as? String ?? object?["createdAt"] as? String ?? ""
        }
        let newestFirst = rows.indices.sorted { stamp(rows[$0]) > stamp(rows[$1]) }
        guard let bounded = try? EncodedPrefix.largestPrefix(
            count: max(0, rows.count - 1), maximumEncodedBytes: maxBytes,
            encode: { count in
                let kept = Set(newestFirst.prefix(count))
                return try JSONSerialization.data(withJSONObject: rows.indices.filter(kept.contains).map { rows[$0] },
                                                  options: [.sortedKeys])
            }
        ) else { return (data, 0) }
        return (bounded.data, rows.count - bounded.included)
    }

    nonisolated static func digestsPrunedToExistingFiles(_ digests: [String: SnapshotFileDigest], in dir: URL) -> [String: SnapshotFileDigest] {
        digests.filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.key).path) }
    }
}
